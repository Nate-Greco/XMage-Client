//! Client side of the JBoss Remoting 2 Bisocket callback transport.
//!
//! The secondary control connection is a raw TCP stream. Initial registration
//! uses action byte 2; recovery replaces the server's existing control socket
//! with action byte 3. Both carry Java writeUTF(listenerId). Server command 4
//! asks the client to open a fresh callback socket, identified with action byte
//! 4 before the Java stream handshake. Callback messages then use the normal
//! Remoting record codec plus the callback transport-ACK exchange.

use std::io::{self, Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::time::{Duration, Instant};

use bytes::Bytes;
use xmage_java_ser::{DecodeLimits, ObjectGraph, StreamItem};

use crate::connection::{ConnectionError, RemotingConnection};
use crate::frame::{CallbackRecord, RemotingRecord};

const ACTION_CONTROL_SOCKET: u8 = 2; // JBoss CREATE_CONTROL_SOCKET
const ACTION_RECREATE_CONTROL_SOCKET: u8 = 3; // JBoss RECREATE_CONTROL_SOCKET
const ACTION_CALLBACK_SOCKET: u8 = 4; // JBoss CREATE_ORDINARY_SOCKET

const CONTROL_PING: u8 = 1;
const CONTROL_PING_INTERVAL: Duration = Duration::from_millis(5_000);
const SERVER_CREATE_CALLBACK_SOCKET: u8 = 4;

fn decode_command(command: u8) -> Result<BisocketCommand, BisocketError> {
    match command {
        CONTROL_PING => Ok(BisocketCommand::Ping),
        SERVER_CREATE_CALLBACK_SOCKET => Ok(BisocketCommand::CreateCallbackSocket),
        other => Err(BisocketError::UnexpectedCommand(other)),
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BisocketCommand {
    Ping,
    CreateCallbackSocket,
}

#[derive(Debug)]
pub enum BisocketError {
    Io(io::Error),
    Connection(ConnectionError),
    InvalidListenerIdLength(usize),
    UnexpectedCommand(u8),
}

impl std::fmt::Display for BisocketError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io(error) => write!(formatter, "Bisocket control I/O: {error}"),
            Self::Connection(error) => write!(formatter, "Bisocket callback socket: {error}"),
            Self::InvalidListenerIdLength(length) => write!(
                formatter,
                "listener id modified-UTF length {length} exceeds Java writeUTF limit"
            ),
            Self::UnexpectedCommand(command) => {
                write!(
                    formatter,
                    "unexpected JBoss Bisocket control command {command}"
                )
            }
        }
    }
}

impl std::error::Error for BisocketError {}

impl From<io::Error> for BisocketError {
    fn from(value: io::Error) -> Self {
        Self::Io(value)
    }
}

impl From<ConnectionError> for BisocketError {
    fn from(value: ConnectionError) -> Self {
        Self::Connection(value)
    }
}

/// One identified callback control connection. The caller polls commands and
/// opens a callback socket each time the server asks for one.
pub struct BisocketControl {
    stream: TcpStream,
    secondary_addr: SocketAddr,
    listener_id: String,
    connect_timeout: Duration,
    io_timeout: Duration,
    limits: DecodeLimits,
    last_ping_at: Instant,
    sent_ping_count: u64,
}

impl BisocketControl {
    /// Connect to the JBoss secondary port and register the control-socket role.
    ///
    /// This is intentionally not a Java object stream: the identification frame
    /// is raw action plus writeUTF(listenerId) data and the server then sends raw
    /// one-byte commands on the same TCP stream.
    pub fn connect(
        secondary_addr: SocketAddr,
        listener_id: impl Into<String>,
        connect_timeout: Duration,
        io_timeout: Duration,
        limits: DecodeLimits,
    ) -> Result<Self, BisocketError> {
        Self::connect_with_action(
            secondary_addr,
            listener_id.into(),
            connect_timeout,
            io_timeout,
            limits,
            ACTION_CONTROL_SOCKET,
        )
    }

    /// Replace an existing server-side callback control socket for this listener.
    ///
    /// JBoss action 3 is not equivalent to action 2: the server uses it to
    /// replace the control stream held by the active callback ClientInvoker.
    pub fn reconnect(
        secondary_addr: SocketAddr,
        listener_id: impl Into<String>,
        connect_timeout: Duration,
        io_timeout: Duration,
        limits: DecodeLimits,
    ) -> Result<Self, BisocketError> {
        Self::connect_with_action(
            secondary_addr,
            listener_id.into(),
            connect_timeout,
            io_timeout,
            limits,
            ACTION_RECREATE_CONTROL_SOCKET,
        )
    }

    fn connect_with_action(
        secondary_addr: SocketAddr,
        listener_id: String,
        connect_timeout: Duration,
        io_timeout: Duration,
        limits: DecodeLimits,
        action: u8,
    ) -> Result<Self, BisocketError> {
        let identify = action_frame(action, &listener_id)?;
        let mut stream = TcpStream::connect_timeout(&secondary_addr, connect_timeout)?;
        stream.set_nodelay(true)?;
        stream.set_read_timeout(Some(io_timeout))?;
        stream.set_write_timeout(Some(io_timeout))?;
        stream.write_all(&identify)?;
        stream.flush()?;

        Ok(Self {
            stream,
            secondary_addr,
            listener_id,
            connect_timeout,
            io_timeout,
            limits,
            last_ping_at: Instant::now(),
            sent_ping_count: 0,
        })
    }

    pub fn peer_addr(&self) -> Option<SocketAddr> {
        self.stream.peer_addr().ok()
    }

    /// Send a client-originated keepalive when the JBoss control-ping interval expires.
    /// The server updates its liveness deadline whenever it reads this byte.
    fn send_ping_if_due(&mut self) -> Result<(), BisocketError> {
        if self.last_ping_at.elapsed() < CONTROL_PING_INTERVAL {
            return Ok(());
        }
        self.stream.write_all(&[CONTROL_PING])?;
        self.stream.flush()?;
        self.last_ping_at = Instant::now();
        self.sent_ping_count = self.sent_ping_count.saturating_add(1);
        Ok(())
    }

    /// Number of successful client-originated control keepalives on this socket.
    pub fn sent_ping_count(&self) -> u64 {
        self.sent_ping_count
    }

    /// Read one raw command while keeping the control socket alive during idle waits.
    /// The timeout wakes this blocking path at each ping deadline.
    pub fn receive_command(&mut self) -> Result<BisocketCommand, BisocketError> {
        loop {
            self.send_ping_if_due()?;
            let until_ping = CONTROL_PING_INTERVAL.saturating_sub(self.last_ping_at.elapsed());
            let read_timeout = self.io_timeout.min(until_ping.max(Duration::from_millis(1)));
            self.stream.set_read_timeout(Some(read_timeout))?;

            let mut command = [0u8; 1];
            match self.stream.read(&mut command) {
                Ok(0) => {
                    return Err(BisocketError::Io(io::Error::from(
                        io::ErrorKind::UnexpectedEof,
                    )));
                }
                Ok(_) => {
                    self.stream.set_read_timeout(Some(self.io_timeout))?;
                    return decode_command(command[0]);
                }
                Err(error)
                    if matches!(
                        error.kind(),
                        io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut | io::ErrorKind::Interrupted
                    ) =>
                {
                    continue;
                }
                Err(error) => return Err(BisocketError::Io(error)),
            }
        }
    }

    /// Try to read one server control command without blocking.
    pub fn try_receive_command(&mut self) -> Result<Option<BisocketCommand>, BisocketError> {
        self.send_ping_if_due()?;
        self.stream.set_nonblocking(true)?;
        let result = (|| {
            let mut command = [0u8; 1];
            loop {
                match self.stream.read(&mut command) {
                    Ok(0) => {
                        return Err(BisocketError::Io(io::Error::from(
                            io::ErrorKind::UnexpectedEof,
                        )));
                    }
                    Ok(_) => return decode_command(command[0]).map(Some),
                    Err(error) if error.kind() == io::ErrorKind::WouldBlock => return Ok(None),
                    Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                    Err(error) => return Err(BisocketError::Io(error)),
                }
            }
        })();
        let restore = self.stream.set_nonblocking(false);
        match (result, restore) {
            (Err(error), _) => Err(error),
            (Ok(_), Err(error)) => Err(BisocketError::Io(error)),
            (Ok(value), Ok(())) => Ok(value),
        }
    }

    /// Open one callback socket after the server sends CREATE_CALLBACK_SOCKET.
    /// The callback role action frame must precede the Java stream header.
    pub fn open_callback_socket(&self) -> Result<CallbackSocket, BisocketError> {
        let identify = action_frame(ACTION_CALLBACK_SOCKET, &self.listener_id)?;
        let mut stream = TcpStream::connect_timeout(&self.secondary_addr, self.connect_timeout)?;
        stream.set_nodelay(true)?;
        stream.set_read_timeout(Some(self.io_timeout))?;
        stream.set_write_timeout(Some(self.io_timeout))?;
        stream.write_all(&identify)?;
        stream.flush()?;

        let connection = RemotingConnection::handshake(stream, self.io_timeout, self.limits)?;
        Ok(CallbackSocket { connection })
    }

    pub fn shutdown(&self) {
        let _ = self.stream.shutdown(std::net::Shutdown::Both);
    }
}

/// One callback socket. Transport ACKs are consumed and answered internally so
/// the caller only receives application-level Remoting messages or closure.
pub struct CallbackSocket {
    connection: RemotingConnection,
}

impl CallbackSocket {
    pub fn peer_addr(&self) -> Option<SocketAddr> {
        self.connection.peer_addr()
    }

    pub fn receive_record(&mut self) -> Result<RemotingRecord, BisocketError> {
        self.receive_record_with_raw().map(|(record, _raw)| record)
    }

    /// Receive one application callback together with its exact serialized
    /// record bytes. Standalone transport ACKs are answered and omitted.
    pub fn receive_record_with_raw_bytes(
        &mut self,
    ) -> Result<(RemotingRecord, Bytes), BisocketError> {
        self.receive_record_impl(false)?
            .ok_or(BisocketError::Connection(ConnectionError::Closed))
    }

    /// Try to receive one application callback without blocking.
    pub fn try_receive_record_with_raw_bytes(
        &mut self,
    ) -> Result<Option<(RemotingRecord, Bytes)>, BisocketError> {
        self.receive_record_impl(true)
    }

    fn receive_record_impl(
        &mut self,
        nonblocking: bool,
    ) -> Result<Option<(RemotingRecord, Bytes)>, BisocketError> {
        loop {
            let received = if nonblocking {
                self.connection
                    .try_receive_callback_record_with_raw_bytes()?
            } else {
                Some(self.connection.receive_callback_record_with_raw_bytes()?)
            };
            let Some((record, raw)) = received else {
                return Ok(None);
            };
            match record {
                CallbackRecord::TransportAck { .. } => {
                    self.connection.send_transport_ack()?;
                }
                CallbackRecord::Closing { bytes_consumed } => {
                    return Ok(Some((RemotingRecord::Closing { bytes_consumed }, raw)));
                }
                CallbackRecord::Message {
                    version,
                    payload,
                    decoded,
                } => {
                    return Ok(Some((
                        RemotingRecord::Message {
                            version,
                            payload,
                            decoded,
                        },
                        raw,
                    )));
                }
            }
        }
    }

    /// Compatibility wrapper that copies the retained record into a Vec.
    /// The client-core callback path uses the Bytes-returning variant.
    pub fn receive_record_with_raw(&mut self) -> Result<(RemotingRecord, Vec<u8>), BisocketError> {
        self.receive_record_with_raw_bytes()
            .map(|(record, raw)| (record, raw.to_vec()))
    }

    /// Callback replies are uncommon (the stock server normally pushes oneway
    /// invocations), but non-oneway callback requests require a response.
    pub fn send_message(
        &mut self,
        graph: &ObjectGraph,
        items: &[StreamItem],
    ) -> Result<(), BisocketError> {
        self.connection.send_message(graph, items)?;
        Ok(())
    }

    pub fn send_closing(&mut self) -> Result<(), BisocketError> {
        self.connection.send_closing()?;
        Ok(())
    }

    pub fn shutdown(&self) {
        self.connection.shutdown();
    }
}

/// Encode the raw JBoss secondary-port identification frame:
/// action byte, unsigned-short big-endian modified-UTF length, then UTF bytes.
///
/// JBoss listener IDs are normally UUID strings. This encoder supports all
/// Java UTF-16 code units, including NUL and supplementary Unicode values.
pub fn action_frame(action: u8, listener_id: &str) -> Result<Vec<u8>, BisocketError> {
    // The modified-UTF encoding is at most twice the UTF-8 byte length for
    // Rust strings (NUL is the widest case). Cap the initial reservation at
    // the Java writeUTF limit and grow only if the actual encoding requires it.
    let capacity = 3 + listener_id
        .len()
        .saturating_mul(2)
        .min(usize::from(u16::MAX));
    let mut frame = Vec::with_capacity(capacity);
    frame.extend_from_slice(&[action, 0, 0]);

    let mut encoded_len = 0usize;
    for unit in listener_id.encode_utf16() {
        let width = match unit {
            0x0001..=0x007f => 1,
            0x0000..=0x07ff => 2,
            _ => 3,
        };
        encoded_len = encoded_len
            .checked_add(width)
            .ok_or(BisocketError::InvalidListenerIdLength(usize::MAX))?;

        // Stop growing once writeUTF's u16 limit is exceeded, but finish
        // counting so the error reports the exact modified-UTF byte length.
        if encoded_len > usize::from(u16::MAX) {
            continue;
        }

        match unit {
            0x0001..=0x007f => frame.push(unit as u8),
            0x0000..=0x07ff => {
                frame.push((0xc0 | ((unit >> 6) & 0x1f)) as u8);
                frame.push((0x80 | (unit & 0x3f)) as u8);
            }
            _ => {
                frame.push((0xe0 | ((unit >> 12) & 0x0f)) as u8);
                frame.push((0x80 | ((unit >> 6) & 0x3f)) as u8);
                frame.push((0x80 | (unit & 0x3f)) as u8);
            }
        }
    }

    let length = u16::try_from(encoded_len)
        .map_err(|_| BisocketError::InvalidListenerIdLength(encoded_len))?;
    frame[1..3].copy_from_slice(&length.to_be_bytes());
    Ok(frame)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;
    use std::thread;

    use xmage_java_ser::{GraphBuilder, JavaString, NodeId, ValueNode, encode_stream};

    use crate::frame::{REMOTING_CLOSING, decode_next_remoting_record};

    fn limits() -> DecodeLimits {
        DecodeLimits::default()
    }

    fn message(text: &str) -> (ObjectGraph, Vec<StreamItem>) {
        let mut builder = GraphBuilder::new();
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(node, ValueNode::String(JavaString::from(text)))
            .unwrap();
        let graph = builder.finish().unwrap();
        (
            graph,
            vec![
                StreamItem::BlockData(vec![22]),
                StreamItem::Reset,
                StreamItem::Object(NodeId(0)),
            ],
        )
    }

    fn read_action(stream: &mut TcpStream) -> (u8, String) {
        let mut header = [0u8; 3];
        stream.read_exact(&mut header).unwrap();
        let length = u16::from_be_bytes([header[1], header[2]]) as usize;
        let mut encoded = vec![0u8; length];
        stream.read_exact(&mut encoded).unwrap();
        (header[0], String::from_utf8(encoded).unwrap())
    }

    #[test]
    fn action_frame_uses_java_write_utf_length_prefix() {
        assert_eq!(
            action_frame(2, "listener-1").unwrap(),
            [vec![2, 0, 10], b"listener-1".to_vec()].concat()
        );

        assert_eq!(
            action_frame(4, "a\0b").unwrap(),
            [4, 0, 4, b'a', 0xc0, 0x80, b'b']
        );
        assert!(matches!(
            action_frame(4, &"x".repeat(65_536)),
            Err(BisocketError::InvalidListenerIdLength(_))
        ));
    }

    #[test]
    fn control_socket_receives_ping_and_opens_an_identified_callback_socket() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server_thread = thread::spawn(move || {
            let (mut control, _) = listener.accept().unwrap();
            assert_eq!(
                read_action(&mut control),
                (ACTION_CONTROL_SOCKET, "listener-2".into())
            );

            control
                .write_all(&[CONTROL_PING, SERVER_CREATE_CALLBACK_SOCKET])
                .unwrap();
            control.flush().unwrap();

            let (mut callback, _) = listener.accept().unwrap();
            assert_eq!(
                read_action(&mut callback),
                (ACTION_CALLBACK_SOCKET, "listener-2".into())
            );

            let mut header = [0u8; 4];
            callback.read_exact(&mut header).unwrap();
            assert_eq!(header, [0xac, 0xed, 0x00, 0x05]);
            callback.write_all(&header).unwrap();
            callback.flush().unwrap();
        });

        let mut control = BisocketControl::connect(
            address,
            "listener-2",
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();

        assert_eq!(control.receive_command().unwrap(), BisocketCommand::Ping);
        assert_eq!(
            control.receive_command().unwrap(),
            BisocketCommand::CreateCallbackSocket
        );

        let callback = control.open_callback_socket().unwrap();
        assert!(callback.peer_addr().is_some());
        callback.shutdown();
        control.shutdown();
        server_thread.join().unwrap();
    }

    #[test]
    fn callback_socket_answers_transport_ack_before_delivering_message() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();
        let (graph, items) = message("callback");
        let serialized = encode_stream(&graph, &items, limits()).unwrap();
        let body = serialized[4..].to_vec();

        let server_thread = thread::spawn(move || {
            let (mut peer, _) = listener.accept().unwrap();
            let mut header = [0u8; 4];
            peer.read_exact(&mut header).unwrap();
            assert_eq!(header, [0xac, 0xed, 0x00, 0x05]);
            peer.write_all(&header).unwrap();
            peer.flush().unwrap();

            peer.write_all(&[0x77, 0x01, 0x01]).unwrap();
            peer.flush().unwrap();

            let mut ack = [0u8; 3];
            peer.read_exact(&mut ack).unwrap();
            assert_eq!(ack, [0x77, 0x01, 0x01]);

            peer.write_all(&body).unwrap();
            peer.flush().unwrap();
        });

        let stream = TcpStream::connect(address).unwrap();
        let connection =
            RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();
        let mut callback = CallbackSocket { connection };

        let RemotingRecord::Message {
            version,
            payload,
            decoded,
        } = callback.receive_record().unwrap()
        else {
            panic!("expected callback message");
        };
        assert_eq!(version, 22);
        assert_eq!(decoded.graph.roots(), &[payload]);
        assert!(matches!(
            decoded.graph.node(payload),
            Some(ValueNode::String(value)) if value.try_to_string().as_deref() == Some("callback")
        ));

        callback.shutdown();
        server_thread.join().unwrap();
    }

    #[test]
    fn callback_closing_marker_is_forwarded_to_the_receiver() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();
        let server_thread = thread::spawn(move || {
            let (mut peer, _) = listener.accept().unwrap();
            let mut header = [0u8; 4];
            peer.read_exact(&mut header).unwrap();
            peer.write_all(&header).unwrap();
            peer.write_all(&[0x77, 0x02, REMOTING_CLOSING, REMOTING_CLOSING])
                .unwrap();
            peer.flush().unwrap();
        });

        let stream = TcpStream::connect(address).unwrap();
        let connection =
            RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();
        let mut callback = CallbackSocket { connection };
        assert!(matches!(
            callback.receive_record().unwrap(),
            RemotingRecord::Closing { bytes_consumed: 4 }
        ));
        callback.shutdown();
        server_thread.join().unwrap();
    }

    #[test]
    fn action_frame_matches_known_ascii_bytes() {
        assert_eq!(
            action_frame(4, "abc").unwrap(),
            vec![4, 0, 3, b'a', b'b', b'c']
        );
    }

    #[test]
    fn invalid_control_command_is_rejected() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();
        let server_thread = thread::spawn(move || {
            let (mut peer, _) = listener.accept().unwrap();
            let _ = read_action(&mut peer);
            peer.write_all(&[99]).unwrap();
        });

        let mut control = BisocketControl::connect(
            address,
            "listener-3",
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        assert!(matches!(
            control.receive_command(),
            Err(BisocketError::UnexpectedCommand(99))
        ));
        control.shutdown();
        server_thread.join().unwrap();
    }

    #[test]
    fn closing_marker_remains_a_remoting_close_record() {
        let bytes = [0x77, 0x02, REMOTING_CLOSING, REMOTING_CLOSING];
        assert!(matches!(
            decode_next_remoting_record(&bytes, limits()),
            Ok(RemotingRecord::Closing { bytes_consumed: 4 })
        ));
    }
    #[test]
    fn control_socket_sends_client_ping_when_due() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            assert_eq!(read_action(&mut stream), (2, "listener-ping".into()));
            stream.set_read_timeout(Some(Duration::from_secs(2))).unwrap();
            let mut ping = [0_u8; 1];
            stream.read_exact(&mut ping).unwrap();
            assert_eq!(ping, [CONTROL_PING]);
        });

        let mut control = BisocketControl::connect(
            address,
            "listener-ping",
            Duration::from_secs(1),
            Duration::from_secs(1),
            DecodeLimits::default(),
        ).unwrap();
        control.last_ping_at = std::time::Instant::now() - CONTROL_PING_INTERVAL;
        assert_eq!(control.try_receive_command().unwrap(), None);
        assert_eq!(control.sent_ping_count(), 1);
        server.join().unwrap();
    }


    #[test]
    fn blocking_control_read_sends_due_ping_before_waiting_for_command() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            assert_eq!(read_action(&mut stream), (2, "listener-blocking-ping".into()));
            stream.set_read_timeout(Some(Duration::from_secs(2))).unwrap();
            let mut ping = [0_u8; 1];
            stream.read_exact(&mut ping).unwrap();
            assert_eq!(ping, [CONTROL_PING]);
            stream.write_all(&[SERVER_CREATE_CALLBACK_SOCKET]).unwrap();
            stream.flush().unwrap();
        });

        let mut control = BisocketControl::connect(
            address,
            "listener-blocking-ping",
            Duration::from_secs(1),
            Duration::from_secs(1),
            DecodeLimits::default(),
        ).unwrap();
        control.last_ping_at = Instant::now() - CONTROL_PING_INTERVAL;
        assert_eq!(
            control.receive_command().unwrap(),
            BisocketCommand::CreateCallbackSocket
        );
        assert_eq!(control.sent_ping_count(), 1);
        server.join().unwrap();
    }
}
