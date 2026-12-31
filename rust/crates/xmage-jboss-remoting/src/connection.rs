//! Persistent TCP connection carrying JBoss Remoting 2 object-stream records.
//!
//! The stream header is exchanged once per socket. Each subsequent message is
//! an independent version/reset/object record. The reader handles partial TCP
//! frames and retains trailing records already read from the socket.

use std::io::{self, Read, Write};
use std::net::{Shutdown, SocketAddr, TcpStream};
use std::time::Duration;

use bytes::{Buf, Bytes, BytesMut};
use xmage_java_ser::{DecodeLimits, JavaSerError, ObjectGraph, StreamItem, encode_stream};

use crate::frame::{
    CallbackRecord, FrameError, RemotingRecord, closing_block, decode_next_callback_record,
    decode_next_remoting_record,
};

const STREAM_HEADER: [u8; 4] = [0xac, 0xed, 0x00, 0x05];
const READ_CHUNK_SIZE: usize = 8 * 1024;

#[derive(Debug)]
pub enum ConnectionError {
    Io(io::Error),
    Frame(FrameError),
    Serialization(JavaSerError),
    InvalidStreamHeader,
    MessageTooLarge { limit: usize, actual: usize },
    Closed,
}

impl std::fmt::Display for ConnectionError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io(error) => write!(formatter, "remoting socket I/O: {error}"),
            Self::Frame(error) => write!(formatter, "invalid remoting record: {error:?}"),
            Self::Serialization(error) => {
                write!(formatter, "remoting serialization: {error:?}")
            }
            Self::InvalidStreamHeader => {
                formatter.write_str("peer sent an invalid Java serialization stream header")
            }
            Self::MessageTooLarge { limit, actual } => {
                write!(
                    formatter,
                    "remoting message exceeds {limit} bytes ({actual})"
                )
            }
            Self::Closed => formatter.write_str("remoting connection is closed"),
        }
    }
}

impl std::error::Error for ConnectionError {}

impl ConnectionError {
    pub fn is_closed(&self) -> bool {
        matches!(self, Self::Closed)
    }
}

impl From<io::Error> for ConnectionError {
    fn from(error: io::Error) -> Self {
        if matches!(
            error.kind(),
            io::ErrorKind::UnexpectedEof
                | io::ErrorKind::ConnectionReset
                | io::ErrorKind::ConnectionAborted
                | io::ErrorKind::BrokenPipe
        ) {
            Self::Closed
        } else {
            Self::Io(error)
        }
    }
}

impl From<FrameError> for ConnectionError {
    fn from(error: FrameError) -> Self {
        Self::Frame(error)
    }
}

impl From<JavaSerError> for ConnectionError {
    fn from(error: JavaSerError) -> Self {
        Self::Serialization(error)
    }
}

/// One authenticated or unauthenticated JBoss socket. Exactly one task should
/// own a connection at a time; serialize requests through its mutable API.
pub struct RemotingConnection {
    stream: TcpStream,
    input: BytesMut,
    limits: DecodeLimits,
    max_buffered_bytes: usize,
}

impl RemotingConnection {
    /// Dial a primary or secondary JBoss Remoting socket.
    pub fn connect(
        address: SocketAddr,
        connect_timeout: Duration,
        io_timeout: Duration,
        limits: DecodeLimits,
    ) -> Result<Self, ConnectionError> {
        let stream = TcpStream::connect_timeout(&address, connect_timeout)?;
        Self::handshake(stream, io_timeout, limits)
    }

    /// Wrap a connected socket and exchange the Java ObjectStream headers.
    /// Both peers write their header before reading the other side's header.
    pub fn handshake(
        mut stream: TcpStream,
        io_timeout: Duration,
        limits: DecodeLimits,
    ) -> Result<Self, ConnectionError> {
        stream.set_nodelay(true)?;
        stream.set_read_timeout(Some(io_timeout))?;
        stream.set_write_timeout(Some(io_timeout))?;

        stream.write_all(&STREAM_HEADER)?;
        stream.flush()?;

        let mut remote_header = [0u8; 4];
        stream.read_exact(&mut remote_header)?;
        if remote_header != STREAM_HEADER {
            return Err(ConnectionError::InvalidStreamHeader);
        }

        let max_buffered_bytes = limits.max_message_bytes.saturating_add(READ_CHUNK_SIZE);

        Ok(Self {
            stream,
            input: BytesMut::with_capacity(READ_CHUNK_SIZE),
            limits,
            max_buffered_bytes,
        })
    }

    pub fn peer_addr(&self) -> Option<SocketAddr> {
        self.stream.peer_addr().ok()
    }

    pub fn local_addr(&self) -> Option<SocketAddr> {
        self.stream.local_addr().ok()
    }

    pub fn set_read_timeout(&self, timeout: Option<Duration>) -> io::Result<()> {
        self.stream.set_read_timeout(timeout)
    }

    pub fn set_write_timeout(&self, timeout: Option<Duration>) -> io::Result<()> {
        self.stream.set_write_timeout(timeout)
    }

    /// Send one serialized Java stream containing a single JBoss message.
    ///
    /// The four-byte ObjectOutputStream header is removed because it was already
    /// exchanged during the socket handshake. The encoded message still carries
    /// its required Remoting version block and TC_RESET.
    pub fn send_serialized_stream(&mut self, serialized: &[u8]) -> Result<(), ConnectionError> {
        if serialized.len() < STREAM_HEADER.len()
            || serialized[..STREAM_HEADER.len()] != STREAM_HEADER
        {
            return Err(ConnectionError::InvalidStreamHeader);
        }

        let body = &serialized[STREAM_HEADER.len()..];
        if body.len() > self.limits.max_message_bytes {
            return Err(ConnectionError::MessageTooLarge {
                limit: self.limits.max_message_bytes,
                actual: body.len(),
            });
        }

        self.stream.write_all(body)?;
        self.stream.flush()?;
        Ok(())
    }

    /// Encode and send a graph/stream-item message. This is the normal path for
    /// protocol request builders; the socket writer is the sole stream owner.
    pub fn send_message(
        &mut self,
        graph: &ObjectGraph,
        items: &[StreamItem],
    ) -> Result<(), ConnectionError> {
        let serialized = encode_stream(graph, items, self.limits)?;
        self.send_serialized_stream(&serialized)
    }

    /// Read exactly one record from the persistent stream. Partial frames cause
    /// another bounded socket read; any bytes after this record remain buffered.
    pub fn receive_record(&mut self) -> Result<RemotingRecord, ConnectionError> {
        loop {
            if !self.input.is_empty() {
                match decode_next_remoting_record(&self.input, self.limits) {
                    Ok(record) => {
                        let consumed = match &record {
                            RemotingRecord::Closing { bytes_consumed } => *bytes_consumed,
                            RemotingRecord::Message { decoded, .. } => decoded.bytes_consumed,
                        };
                        self.input.advance(consumed);
                        return Ok(record);
                    }
                    Err(FrameError::Serialization(JavaSerError::UnexpectedEof)) => {}
                    Err(error) => return Err(ConnectionError::Frame(error)),
                }
            }

            let mut chunk = [0u8; READ_CHUNK_SIZE];
            let read = match self.stream.read(&mut chunk) {
                Ok(read) => read,
                Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                Err(error) => return Err(error.into()),
            };
            if read == 0 {
                return Err(ConnectionError::Closed);
            }

            let new_len = self.input.len().saturating_add(read);
            if new_len > self.max_buffered_bytes {
                return Err(ConnectionError::MessageTooLarge {
                    limit: self.max_buffered_bytes,
                    actual: new_len,
                });
            }
            self.input.extend_from_slice(&chunk[..read]);
        }
    }

    /// Read one callback-channel record together with the exact bytes consumed
    /// from the persistent Java object stream. The raw bytes exclude the stream
    /// header (exchanged once during handshake) and any later coalesced records.
    /// Read one callback record and retain its exact bytes without copying.
    /// Bytes::freeze shares the input allocation; split_to advances the buffer
    /// while preserving any coalesced records for the next receive call.
    pub fn receive_callback_record_with_raw_bytes(
        &mut self,
    ) -> Result<(CallbackRecord, Bytes), ConnectionError> {
        self.read_callback_record(false)?
            .ok_or(ConnectionError::Closed)
    }

    /// Try to read one callback record without blocking. Partial records remain
    /// buffered and are completed by a later call. The socket is returned to
    /// blocking mode before this method returns.
    pub fn try_receive_callback_record_with_raw_bytes(
        &mut self,
    ) -> Result<Option<(CallbackRecord, Bytes)>, ConnectionError> {
        self.stream.set_nonblocking(true)?;
        let result = self.read_callback_record(true);
        let restore = self.stream.set_nonblocking(false);
        match (result, restore) {
            (Err(error), _) => Err(error),
            (Ok(_), Err(error)) => Err(ConnectionError::Io(error)),
            (Ok(value), Ok(())) => Ok(value),
        }
    }

    fn read_callback_record(
        &mut self,
        nonblocking: bool,
    ) -> Result<Option<(CallbackRecord, Bytes)>, ConnectionError> {
        loop {
            if !self.input.is_empty() {
                match decode_next_callback_record(&self.input, self.limits) {
                    Ok(record) => {
                        let consumed = match &record {
                            CallbackRecord::TransportAck { bytes_consumed }
                            | CallbackRecord::Closing { bytes_consumed } => *bytes_consumed,
                            CallbackRecord::Message { decoded, .. } => decoded.bytes_consumed,
                        };
                        // Prefer a shared slice for normal-sized buffers, but
                        // copy when a tiny record would otherwise pin a very
                        // large allocation for the lifetime of the callback.
                        let retain_threshold = consumed.saturating_mul(4).max(READ_CHUNK_SIZE);
                        let raw = if self.input.capacity() > retain_threshold {
                            let raw = Bytes::copy_from_slice(&self.input[..consumed]);
                            self.input.advance(consumed);
                            raw
                        } else {
                            self.input.split_to(consumed).freeze()
                        };
                        return Ok(Some((record, raw)));
                    }
                    Err(FrameError::Serialization(JavaSerError::UnexpectedEof)) => {}
                    Err(error) => return Err(ConnectionError::Frame(error)),
                }
            }

            let mut chunk = [0u8; READ_CHUNK_SIZE];
            let read = match self.stream.read(&mut chunk) {
                Ok(0) => return Err(ConnectionError::Closed),
                Ok(read) => read,
                Err(error) if nonblocking && error.kind() == io::ErrorKind::WouldBlock => {
                    return Ok(None);
                }
                Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                Err(error) => return Err(ConnectionError::from(error)),
            };

            let new_len = self.input.len().saturating_add(read);
            if new_len > self.max_buffered_bytes {
                return Err(ConnectionError::MessageTooLarge {
                    limit: self.max_buffered_bytes,
                    actual: new_len,
                });
            }
            self.input.extend_from_slice(&chunk[..read]);
        }
    }

    /// Allocation-based compatibility wrapper. Internal callback dispatch uses
    /// receive_callback_record_with_raw_bytes to keep the hot path zero-copy.
    pub fn receive_callback_record_with_raw(
        &mut self,
    ) -> Result<(CallbackRecord, Vec<u8>), ConnectionError> {
        self.receive_callback_record_with_raw_bytes()
            .map(|(record, raw)| (record, raw.to_vec()))
    }

    /// Read one callback-channel record, discarding its raw bytes. Prefer
    /// receive_callback_record_with_raw when callback preservation is required.
    pub fn receive_callback_record(&mut self) -> Result<CallbackRecord, ConnectionError> {
        self.receive_callback_record_with_raw()
            .map(|(record, _raw)| record)
    }

    /// Send the matching JBoss transport acknowledgement on a callback socket.
    pub fn send_transport_ack(&mut self) -> Result<(), ConnectionError> {
        self.stream.write_all(&[0x77, 0x01, 0x01])?;
        self.stream.flush()?;
        Ok(())
    }

    /// Write JBoss's pooled-connection closing marker before shutting down.
    pub fn send_closing(&mut self) -> Result<(), ConnectionError> {
        self.stream.write_all(&closing_block())?;
        self.stream.flush()?;
        Ok(())
    }

    pub fn shutdown(&self) {
        let _ = self.stream.shutdown(Shutdown::Both);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;
    use std::thread;
    use xmage_java_ser::{GraphBuilder, JavaString, NodeId, ValueNode};

    use crate::frame::REMOTING_CLOSING;

    fn limits() -> DecodeLimits {
        DecodeLimits::default()
    }

    fn message(text: &str) -> (ObjectGraph, Vec<StreamItem>) {
        let mut builder = GraphBuilder::new();
        let id = builder.reserve_node().unwrap();
        builder
            .define_node(id, ValueNode::String(JavaString::from(text)))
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

    fn pair() -> (TcpStream, TcpStream) {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();
        let client = TcpStream::connect(address).unwrap();
        let (server, _) = listener.accept().unwrap();
        (client, server)
    }

    #[test]
    fn exchanges_java_stream_headers_before_remoting_records() {
        let (client, mut server) = pair();
        let server_thread = thread::spawn(move || {
            let mut peer_header = [0u8; 4];
            server.read_exact(&mut peer_header).unwrap();
            assert_eq!(peer_header, STREAM_HEADER);
            server.write_all(&STREAM_HEADER).unwrap();
            server.flush().unwrap();
        });

        let connection =
            RemotingConnection::handshake(client, Duration::from_secs(2), limits()).unwrap();
        assert!(connection.peer_addr().is_some());
        server_thread.join().unwrap();
    }

    #[test]
    fn sends_and_receives_records_over_one_persistent_socket() {
        let (client, mut server) = pair();
        let (out_graph, out_items) = message("request");
        let request = encode_stream(&out_graph, &out_items, limits()).unwrap();
        let request_body = request[STREAM_HEADER.len()..].to_vec();
        let (in_graph, in_items) = message("response");
        let response = encode_stream(&in_graph, &in_items, limits()).unwrap();
        let response_body = response[STREAM_HEADER.len()..].to_vec();
        let (second_graph, second_items) = message("second");
        let second_response = encode_stream(&second_graph, &second_items, limits()).unwrap();
        let second_body = second_response[STREAM_HEADER.len()..].to_vec();

        let server_thread = thread::spawn(move || {
            let mut client_header = [0u8; 4];
            server.read_exact(&mut client_header).unwrap();
            assert_eq!(client_header, STREAM_HEADER);
            server.write_all(&STREAM_HEADER).unwrap();
            server.flush().unwrap();

            let mut received_request = vec![0u8; request_body.len()];
            server.read_exact(&mut received_request).unwrap();
            let request_record = decode_next_remoting_record(&received_request, limits()).unwrap();
            assert!(matches!(
                request_record,
                RemotingRecord::Message { version: 22, .. }
            ));

            // Split the first reply to exercise incremental reads; coalesce the
            // next reply in the same write to exercise retained trailing bytes.
            server.write_all(&response_body[..3]).unwrap();
            server.flush().unwrap();
            thread::sleep(Duration::from_millis(10));
            server.write_all(&response_body[3..]).unwrap();
            server.write_all(&second_body).unwrap();
            server.flush().unwrap();
        });

        let mut connection =
            RemotingConnection::handshake(client, Duration::from_secs(2), limits()).unwrap();
        connection.send_message(&out_graph, &out_items).unwrap();

        let RemotingRecord::Message {
            version,
            payload,
            decoded,
        } = connection.receive_record().unwrap()
        else {
            panic!("expected response record");
        };
        assert_eq!(version, 22);
        assert_eq!(decoded.graph.roots(), &[payload]);
        assert!(matches!(
            decoded.graph.node(payload),
            Some(ValueNode::String(value)) if value.try_to_string().as_deref() == Some("response")
        ));

        let RemotingRecord::Message {
            payload: second_payload,
            decoded: second_decoded,
            ..
        } = connection.receive_record().unwrap()
        else {
            panic!("expected second response record");
        };
        assert!(matches!(
            second_decoded.graph.node(second_payload),
            Some(ValueNode::String(value)) if value.try_to_string().as_deref() == Some("second")
        ));

        server_thread.join().unwrap();
    }

    #[test]
    fn retains_coalesced_next_record_bytes() {
        let first = encode_stream(&message("a").0, &message("a").1, limits()).unwrap();
        let second = encode_stream(&message("b").0, &message("b").1, limits()).unwrap();
        let mut combined = first[STREAM_HEADER.len()..].to_vec();
        combined.extend_from_slice(&second[STREAM_HEADER.len()..]);

        let first_record = decode_next_remoting_record(&combined, limits()).unwrap();
        let consumed = match first_record {
            RemotingRecord::Message { decoded, .. } => decoded.bytes_consumed,
            RemotingRecord::Closing { .. } => panic!("not closing"),
        };
        let rest = &combined[consumed..];
        let second_record = decode_next_remoting_record(rest, limits()).unwrap();
        assert!(matches!(second_record, RemotingRecord::Message { .. }));
    }

    #[test]
    fn nonblocking_callback_read_preserves_partial_record_across_polls() {
        let (client, mut server) = pair();
        let (partial_tx, partial_rx) = std::sync::mpsc::channel();
        let (finish_tx, finish_rx) = std::sync::mpsc::channel();
        let (finished_tx, finished_rx) = std::sync::mpsc::channel();

        let server_thread = thread::spawn(move || {
            let mut peer_header = [0u8; 4];
            server.read_exact(&mut peer_header).unwrap();
            assert_eq!(peer_header, STREAM_HEADER);
            server.write_all(&STREAM_HEADER).unwrap();
            server.flush().unwrap();

            let marker = crate::frame::closing_block();
            server.write_all(&marker[..2]).unwrap();
            server.flush().unwrap();
            partial_tx.send(()).unwrap();

            finish_rx.recv().unwrap();
            server.write_all(&marker[2..]).unwrap();
            server.flush().unwrap();
            finished_tx.send(()).unwrap();
        });

        let mut connection =
            RemotingConnection::handshake(client, Duration::from_secs(2), limits()).unwrap();

        partial_rx.recv().unwrap();
        assert!(
            connection
                .try_receive_callback_record_with_raw_bytes()
                .unwrap()
                .is_none()
        );

        finish_tx.send(()).unwrap();
        finished_rx.recv().unwrap();
        let (record, raw) = connection
            .try_receive_callback_record_with_raw_bytes()
            .unwrap()
            .expect("completed closing record should be ready");
        assert!(matches!(
            record,
            CallbackRecord::Closing { bytes_consumed: 4 }
        ));
        assert_eq!(raw.as_ref(), crate::frame::closing_block());

        connection.shutdown();
        server_thread.join().unwrap();
    }

    #[test]
    fn rejects_invalid_peer_stream_header() {
        let (client, mut server) = pair();
        let server_thread = thread::spawn(move || {
            let mut peer_header = [0u8; 4];
            server.read_exact(&mut peer_header).unwrap();
            server.write_all(&[0, 0, 0, 0]).unwrap();
        });

        let result = RemotingConnection::handshake(client, Duration::from_secs(2), limits());
        assert!(matches!(result, Err(ConnectionError::InvalidStreamHeader)));
        server_thread.join().unwrap();
    }

    #[test]
    fn sends_connection_closing_marker() {
        let (client, mut server) = pair();
        let server_thread = thread::spawn(move || {
            let mut peer_header = [0u8; 4];
            server.read_exact(&mut peer_header).unwrap();
            server.write_all(&STREAM_HEADER).unwrap();
            let mut marker = [0u8; 4];
            server.read_exact(&mut marker).unwrap();
            assert_eq!(marker, [0x77, 0x02, REMOTING_CLOSING, REMOTING_CLOSING]);
        });

        let mut connection =
            RemotingConnection::handshake(client, Duration::from_secs(2), limits()).unwrap();
        connection.send_closing().unwrap();
        connection.shutdown();
        server_thread.join().unwrap();
    }
}
