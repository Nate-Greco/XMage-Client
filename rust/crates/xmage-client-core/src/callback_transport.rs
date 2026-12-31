//! Caller-driven Bisocket callback transport for an XMage session.
//!
//! The transport owns the action-2 control connection and the current
//! action-4 callback connection. It handles server-requested callback-socket
//! replacement and feeds decoded callbacks into a bounded dispatcher, but it
//! deliberately does not spawn a thread or impose an async runtime.

use std::fmt;
use std::io;
use std::net::SocketAddr;
use std::time::{Duration, Instant};

use xmage_java_ser::DecodeLimits;
use xmage_jboss_remoting::{BisocketCommand, BisocketControl, BisocketError, CallbackSocket};

use crate::callback_decode::DecodedClientCallback;
use crate::callback_dispatch::{
    CallbackDispatchLimits, CallbackDispatchResult, CallbackDispatcher, CallbackGapResult,
    CallbackPollError,
};
use crate::callback_order::ReorderError;
use crate::session::CallbackLease;

/// Settings needed to register and open a JBoss Bisocket callback transport.
///
/// callback_host/callback_port are the locator values advertised through
/// addListener. secondary_addr is the discovered JBoss secondary Bisocket
/// endpoint used for both the action-2 control socket and action-4 sockets.
pub struct CallbackTransportConfig {
    pub secondary_addr: SocketAddr,
    pub secondary_fallback_addresses: Vec<SocketAddr>,
    pub listener_id: String,
    pub callback_host: String,
    pub callback_port: u16,
    pub callback_session_id: String,
    pub connect_timeout: Duration,
    pub io_timeout: Duration,
    pub decode_limits: DecodeLimits,
    pub dispatch_limits: CallbackDispatchLimits,
    pub first_message_id: i32,
}

impl CallbackTransportConfig {
    pub fn new(
        secondary_addr: SocketAddr,
        listener_id: impl Into<String>,
        callback_host: impl Into<String>,
        callback_port: u16,
        callback_session_id: impl Into<String>,
    ) -> Self {
        Self {
            secondary_addr,
            secondary_fallback_addresses: Vec::new(),
            listener_id: listener_id.into(),
            callback_host: callback_host.into(),
            callback_port,
            callback_session_id: callback_session_id.into(),
            connect_timeout: Duration::from_secs(10),
            io_timeout: Duration::from_secs(30),
            decode_limits: DecodeLimits::default(),
            dispatch_limits: CallbackDispatchLimits::default(),
            first_message_id: 1,
        }
    }

    /// Add DNS results after the preferred secondary Bisocket address.
    /// Duplicates and the primary address are ignored.
    pub fn with_fallback_addresses(
        mut self,
        addresses: impl IntoIterator<Item = SocketAddr>,
    ) -> Self {
        for address in addresses {
            if address != self.secondary_addr
                && !self.secondary_fallback_addresses.contains(&address)
            {
                self.secondary_fallback_addresses.push(address);
            }
        }
        self
    }

    pub fn with_timeouts(mut self, connect_timeout: Duration, io_timeout: Duration) -> Self {
        self.connect_timeout = connect_timeout;
        self.io_timeout = io_timeout;
        self
    }

    pub fn with_decode_limits(mut self, limits: DecodeLimits) -> Self {
        self.decode_limits = limits;
        self
    }

    pub fn with_dispatch_limits(mut self, limits: CallbackDispatchLimits) -> Self {
        self.dispatch_limits = limits;
        self
    }

    pub fn with_first_message_id(mut self, first_message_id: i32) -> Self {
        self.first_message_id = first_message_id;
        self
    }
}

/// Error returned while receiving Bisocket control commands or callbacks.
#[derive(Debug)]
pub enum CallbackTransportError {
    Bisocket(BisocketError),
    CallbackPoll(CallbackPollError),
    CallbackSocketNotReady,
}

impl fmt::Display for CallbackTransportError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Bisocket(error) => write!(formatter, "Bisocket transport: {error}"),
            Self::CallbackPoll(error) => write!(formatter, "callback poll: {error}"),
            Self::CallbackSocketNotReady => {
                formatter.write_str("server has not requested a callback socket yet")
            }
        }
    }
}

impl std::error::Error for CallbackTransportError {}

impl From<BisocketError> for CallbackTransportError {
    fn from(value: BisocketError) -> Self {
        Self::Bisocket(value)
    }
}

impl From<CallbackPollError> for CallbackTransportError {
    fn from(value: CallbackPollError) -> Self {
        Self::CallbackPoll(value)
    }
}

/// Result from one nonblocking poll of both Bisocket channels.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CallbackTransportPoll {
    /// A server PING or callback-socket creation request, if one was ready.
    pub control_command: Option<BisocketCommand>,
    /// One newly decoded callback, if a complete record was ready and queued.
    pub callback: Option<CallbackDispatchResult>,
}

/// An established callback transport. One task should own it and poll both
/// control commands and callback records; no background reader is spawned.
pub struct CallbackTransport {
    control: BisocketControl,
    callback_socket: Option<CallbackSocket>,
    dispatcher: CallbackDispatcher,
    secondary_addresses: Vec<SocketAddr>,
    connect_timeout: Duration,
    io_timeout: Duration,
    decode_limits: DecodeLimits,
    listener_id: String,
    callback_host: String,
    callback_port: u16,
    /// Base JBoss Client session ID used by MageServer RPCs and lease identity.
    callback_session_id: String,
    /// JBoss 2.x scopes inbound callback requests as clientSessionId + "+" + listenerId.
    callback_invocation_session_id: String,
    listener_registered: bool,
}

fn connect_control(
    addresses: &[SocketAddr],
    listener_id: &str,
    connect_timeout: Duration,
    io_timeout: Duration,
    decode_limits: DecodeLimits,
    recreate: bool,
) -> Result<(SocketAddr, BisocketControl), BisocketError> {
    let started = Instant::now();
    let mut last_error = None;

    for address in addresses {
        let remaining = connect_timeout.saturating_sub(started.elapsed());
        if remaining.is_zero() {
            break;
        }
        let connect = if recreate {
            BisocketControl::reconnect(
                *address,
                listener_id.to_owned(),
                remaining,
                io_timeout,
                decode_limits,
            )
        } else {
            BisocketControl::connect(
                *address,
                listener_id.to_owned(),
                remaining,
                io_timeout,
                decode_limits,
            )
        };
        match connect {
            Ok(control) => return Ok((*address, control)),
            Err(error) => last_error = Some(error),
        }
    }

    Err(last_error.unwrap_or_else(|| {
        BisocketError::Io(io::Error::new(
            io::ErrorKind::TimedOut,
            "secondary Bisocket connect timeout elapsed before an address could be attempted",
        ))
    }))
}

fn promote_address(addresses: &mut [SocketAddr], selected: SocketAddr) {
    if let Some(index) = addresses.iter().position(|address| *address == selected) {
        addresses.swap(0, index);
    }
}

impl CallbackTransport {
    pub(crate) fn connect(config: CallbackTransportConfig) -> Result<Self, BisocketError> {
        let mut secondary_addresses = Vec::with_capacity(
            1 + config.secondary_fallback_addresses.len(),
        );
        secondary_addresses.push(config.secondary_addr);
        secondary_addresses.extend(config.secondary_fallback_addresses);

        let (selected, control) = connect_control(
            &secondary_addresses,
            &config.listener_id,
            config.connect_timeout,
            config.io_timeout,
            config.decode_limits,
            false,
        )?;
        promote_address(&mut secondary_addresses, selected);

        // ServerInvokerCallbackHandler sets its callback Client session ID to
        // clientSessionId + "+" + listenerId. Keep this distinct from the base
        // client session ID used for MageServer RPCs and ClientHolderKey leases.
        let callback_invocation_session_id =
            format!("{}+{}", config.callback_session_id, config.listener_id);

        Ok(Self {
            control,
            callback_socket: None,
            dispatcher: CallbackDispatcher::new(config.first_message_id, config.dispatch_limits),
            secondary_addresses,
            connect_timeout: config.connect_timeout,
            io_timeout: config.io_timeout,
            decode_limits: config.decode_limits,
            listener_id: config.listener_id,
            callback_host: config.callback_host,
            callback_port: config.callback_port,
            callback_session_id: config.callback_session_id,
            callback_invocation_session_id,
            listener_registered: false,
        })
    }

    pub fn listener_id(&self) -> &str {
        &self.listener_id
    }

    pub fn callback_session_id(&self) -> &str {
        &self.callback_session_id
    }

    pub fn callback_host(&self) -> &str {
        &self.callback_host
    }

    pub fn callback_port(&self) -> u16 {
        self.callback_port
    }

    pub fn listener_registered(&self) -> bool {
        self.listener_registered
    }

    /// Abruptly close action-2 for the manual live-acceptance fault test.
    #[cfg(feature = "live-acceptance-fault-injection")]
    pub fn disconnect_control_for_live_acceptance(&mut self) {
        self.control.shutdown();
    }

    pub(crate) fn set_listener_registered(&mut self, registered: bool) {
        self.listener_registered = registered;
    }

    /// Recreate the action-2 control connection with JBoss action 3 using its
    /// original endpoint and timeouts. The action-4 socket is closed first, but the callback dispatcher
    /// is retained so queued messages and the ordering cursor survive recovery.
    pub(crate) fn reconnect_control(&mut self) -> Result<(), BisocketError> {
        if let Some(callback) = self.callback_socket.take() {
            callback.shutdown();
        }
        self.control.shutdown();

        let (selected, replacement) = connect_control(
            &self.secondary_addresses,
            &self.listener_id,
            self.connect_timeout,
            self.io_timeout,
            self.decode_limits,
            true,
        )?;
        promote_address(&mut self.secondary_addresses, selected);
        self.control = replacement;
        Ok(())
    }

    pub fn control_peer_addr(&self) -> Option<SocketAddr> {
        self.control.peer_addr()
    }

    pub fn callback_peer_addr(&self) -> Option<SocketAddr> {
        self.callback_socket
            .as_ref()
            .and_then(CallbackSocket::peer_addr)
    }

    pub fn has_callback_socket(&self) -> bool {
        self.callback_socket.is_some()
    }

    /// Number of successful client-originated keepalive writes on this control socket.
    pub fn sent_control_ping_count(&self) -> u64 {
        self.control.sent_ping_count()
    }

    /// Block for one server control command. PING is reported to the caller.
    /// CREATE_CALLBACK_SOCKET is handled immediately; a newly opened socket
    /// replaces and closes the previous callback socket, supporting server-
    /// requested callback-channel recovery without disturbing the control peer.
    pub fn receive_control_command(&mut self) -> Result<BisocketCommand, CallbackTransportError> {
        let command = self.control.receive_command()?;
        if command == BisocketCommand::CreateCallbackSocket {
            let replacement = self.control.open_callback_socket()?;
            if let Some(previous) = self.callback_socket.replace(replacement) {
                previous.shutdown();
            }
        }
        Ok(command)
    }

    /// Try to receive one control command. A newly requested action-4 socket
    /// is opened and replaces the old callback socket before returning.
    pub fn try_receive_control_command(
        &mut self,
    ) -> Result<Option<BisocketCommand>, CallbackTransportError> {
        let command = self.control.try_receive_command()?;
        if command == Some(BisocketCommand::CreateCallbackSocket) {
            let replacement = self.control.open_callback_socket()?;
            if let Some(previous) = self.callback_socket.replace(replacement) {
                previous.shutdown();
            }
        }
        Ok(command)
    }

    /// Try to receive one callback from the active callback socket.
    pub fn try_receive_one(
        &mut self,
    ) -> Result<Option<CallbackDispatchResult>, CallbackTransportError> {
        let Some(socket) = self.callback_socket.as_mut() else {
            return Ok(None);
        };
        self.dispatcher
            .try_receive_one_for_session(
                socket,
                self.decode_limits,
                &self.callback_invocation_session_id,
            )
            .map_err(CallbackTransportError::CallbackPoll)
    }

    /// Poll control and callback channels once without blocking for network
    /// data. This lets a single session task service both sockets and its lease
    /// deadline without a dedicated thread per channel.
    ///
    /// Opening a server-requested action-4 socket still performs its bounded
    /// connect and Java-stream handshake using the configured timeouts.
    pub fn poll_once(&mut self) -> Result<CallbackTransportPoll, CallbackTransportError> {
        let control_command = self.try_receive_control_command()?;
        let callback = self.try_receive_one()?;
        Ok(CallbackTransportPoll {
            control_command,
            callback,
        })
    }

    /// Receive and enqueue one callback, blocking until a complete record is
    /// available. Use try_receive_one or poll_once from an application event loop.
    pub fn receive_one(&mut self) -> Result<CallbackDispatchResult, CallbackTransportError> {
        let socket = self
            .callback_socket
            .as_mut()
            .ok_or(CallbackTransportError::CallbackSocketNotReady)?;
        self.dispatcher
            .receive_one_for_session(
                socket,
                self.decode_limits,
                &self.callback_invocation_session_id,
            )
            .map_err(CallbackTransportError::CallbackPoll)
    }

    /// Insert a callback previously retained by the caller after backpressure.
    pub fn retry_callback(
        &mut self,
        callback: DecodedClientCallback,
    ) -> Result<CallbackDispatchResult, crate::callback_dispatch::CallbackDispatchError> {
        self.dispatcher.offer(callback)
    }

    pub fn pop_ready(&mut self) -> Option<DecodedClientCallback> {
        self.dispatcher.pop_ready()
    }

    pub fn skip_expired_gap(&mut self) -> Result<CallbackGapResult, ReorderError> {
        self.dispatcher.skip_expired_gap()
    }

    pub fn skip_expired_gap_before(
        &mut self,
        protected_message_id: i32,
    ) -> Result<CallbackGapResult, ReorderError> {
        self.dispatcher
            .skip_expired_gap_before(protected_message_id)
    }

    pub fn ready_len(&self) -> usize {
        self.dispatcher.ready_len()
    }

    pub fn pending_len(&self) -> usize {
        self.dispatcher.pending_len()
    }

    pub fn queued_len(&self) -> usize {
        self.dispatcher.queued_len()
    }

    pub fn queued_wire_bytes(&self) -> usize {
        self.dispatcher.queued_wire_bytes()
    }

    pub fn queued_graph_bytes(&self) -> usize {
        self.dispatcher.queued_graph_bytes()
    }

    pub fn expected_message_id(&self) -> i64 {
        self.dispatcher.expected_message_id()
    }

    /// Close the current callback socket and the long-lived control socket.
    /// The caller should removeListener through MageServerRpcSession first.
    pub fn shutdown(&mut self) {
        if let Some(callback) = self.callback_socket.take() {
            callback.shutdown();
        }
        self.control.shutdown();
    }
}

impl Drop for CallbackTransport {
    fn drop(&mut self) {
        self.shutdown();
    }
}

/// A lease or retry duration that cannot be represented as a monotonic deadline.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct LeaseScheduleError {
    pub requested_delay: Duration,
}

impl std::fmt::Display for LeaseScheduleError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            formatter,
            "lease deadline exceeds the platform clock range (requested delay {:?})",
            self.requested_delay
        )
    }
}

impl std::error::Error for LeaseScheduleError {}

fn checked_deadline(now: Instant, delay: Duration) -> Result<Instant, LeaseScheduleError> {
    now.checked_add(delay)
        .ok_or(LeaseScheduleError { requested_delay: delay })
}

/// Monotonic lease-renewal deadline policy for an application-owned timer.
///
/// The networking core does not spawn a timer thread or assume Tokio/async-std.
/// An application timer can sleep until deadline(), test is_due(), invoke
/// MageServerRpcSession::renew_callback_lease, then call mark_renewed() after
/// a successful response. The deadline is based on Instant rather than wall-clock
/// time so system-clock adjustments do not change the lease cadence.
#[derive(Clone, Debug)]
pub struct CallbackLeaseSchedule {
    interval: Duration,
    next_deadline: Instant,
}

impl CallbackLeaseSchedule {
    pub fn new(lease: &CallbackLease, now: Instant) -> Result<Self, LeaseScheduleError> {
        let interval = lease.renewal_interval();
        let next_deadline = checked_deadline(now, interval)?;
        Ok(Self {
            interval,
            next_deadline,
        })
    }

    pub fn interval(&self) -> Duration {
        self.interval
    }

    pub fn deadline(&self) -> Instant {
        self.next_deadline
    }

    pub fn is_due(&self, now: Instant) -> bool {
        now >= self.next_deadline
    }

    pub fn time_until_due(&self, now: Instant) -> Duration {
        self.next_deadline.saturating_duration_since(now)
    }

    /// Reset the next deadline only after the lease renewal was successful.
    pub fn mark_renewed(&mut self, now: Instant) -> Result<(), LeaseScheduleError> {
        self.next_deadline = checked_deadline(now, self.interval)?;
        Ok(())
    }

    /// Defer the next attempt after a transient failure without changing the
    /// server-negotiated normal renewal interval.
    pub fn defer_retry(
        &mut self,
        now: Instant,
        retry_after: Duration,
    ) -> Result<(), LeaseScheduleError> {
        self.next_deadline = checked_deadline(now, retry_after)?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::{TcpListener, TcpStream};
    use std::sync::mpsc;
    use std::thread;

    fn read_action(stream: &mut TcpStream) -> (u8, String) {
        let mut header = [0u8; 3];
        stream.read_exact(&mut header).unwrap();
        let length = u16::from_be_bytes([header[1], header[2]]) as usize;
        let mut encoded = vec![0u8; length];
        stream.read_exact(&mut encoded).unwrap();
        (header[0], String::from_utf8(encoded).unwrap())
    }

    #[test]
    fn secondary_control_connect_falls_back_to_next_resolved_address() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let fallback_address = listener.local_addr().unwrap();
        let rejected_address: SocketAddr = "127.0.0.1:0".parse().unwrap();

        let server = thread::spawn(move || {
            let (mut control, _) = listener.accept().unwrap();
            assert_eq!(read_action(&mut control), (2, "listener-secondary-fallback".into()));
            let mut byte = [0u8; 1];
            // The client closes the action-2 socket when the transport shuts down.
            assert_eq!(control.read(&mut byte).unwrap(), 0);
        });

        let mut transport = CallbackTransport::connect(
            CallbackTransportConfig::new(
                rejected_address,
                "listener-secondary-fallback",
                "127.0.0.1",
                45678,
                "callback-session",
            )
            .with_fallback_addresses([fallback_address])
            .with_timeouts(Duration::from_secs(2), Duration::from_secs(2)),
        )
        .unwrap();

        assert_eq!(transport.control_peer_addr(), Some(fallback_address));
        transport.shutdown();
        server.join().unwrap();
    }

    #[test]
    fn callback_invocation_session_id_includes_listener_id() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (mut control, _) = listener.accept().unwrap();
            assert_eq!(read_action(&mut control), (2, "listener-scoped-id".into()));
            let mut byte = [0u8; 1];
            assert_eq!(control.read(&mut byte).unwrap(), 0);
        });

        let mut transport = CallbackTransport::connect(
            CallbackTransportConfig::new(
                address,
                "listener-scoped-id",
                "127.0.0.1",
                45678,
                "client-session",
            )
            .with_timeouts(Duration::from_secs(2), Duration::from_secs(2)),
        )
        .unwrap();

        assert_eq!(transport.callback_session_id(), "client-session");
        assert_eq!(
            transport.callback_invocation_session_id,
            "client-session+listener-scoped-id"
        );

        transport.shutdown();
        server.join().unwrap();
    }

    #[test]
    fn control_ping_is_reported_and_create_command_opens_callback_socket() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (mut control, _) = listener.accept().unwrap();
            assert_eq!(read_action(&mut control), (2, "listener-transport".into()));
            control.write_all(&[1, 4]).unwrap();
            control.flush().unwrap();

            let (mut callback, _) = listener.accept().unwrap();
            assert_eq!(read_action(&mut callback), (4, "listener-transport".into()));
            let mut header = [0u8; 4];
            callback.read_exact(&mut header).unwrap();
            assert_eq!(header, [0xac, 0xed, 0x00, 0x05]);
            callback.write_all(&header).unwrap();
            callback.flush().unwrap();
        });

        let mut transport = CallbackTransport::connect(
            CallbackTransportConfig::new(
                address,
                "listener-transport",
                "127.0.0.1",
                45678,
                "callback-session",
            )
            .with_timeouts(Duration::from_secs(2), Duration::from_secs(2)),
        )
        .unwrap();

        assert!(!transport.has_callback_socket());
        assert_eq!(
            transport.receive_control_command().unwrap(),
            BisocketCommand::Ping
        );
        assert!(!transport.has_callback_socket());
        assert_eq!(
            transport.receive_control_command().unwrap(),
            BisocketCommand::CreateCallbackSocket
        );
        assert!(transport.has_callback_socket());
        assert!(transport.callback_peer_addr().is_some());

        transport.shutdown();
        server.join().unwrap();
    }

    #[test]
    fn poll_once_nonblocking_services_control_and_callback_channels() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();
        let (control_ready_tx, control_ready_rx) = mpsc::channel();
        let (create_tx, create_rx) = mpsc::channel();
        let (create_written_tx, create_written_rx) = mpsc::channel();
        let (close_callback_tx, close_callback_rx) = mpsc::channel();

        let server = thread::spawn(move || {
            let (mut control, _) = listener.accept().unwrap();
            assert_eq!(read_action(&mut control), (2, "listener-poll".into()));
            control_ready_tx.send(()).unwrap();

            create_rx.recv().unwrap();
            control.write_all(&[4]).unwrap();
            control.flush().unwrap();
            create_written_tx.send(()).unwrap();

            let (mut callback, _) = listener.accept().unwrap();
            assert_eq!(read_action(&mut callback), (4, "listener-poll".into()));
            let mut header = [0u8; 4];
            callback.read_exact(&mut header).unwrap();
            assert_eq!(header, [0xac, 0xed, 0x00, 0x05]);
            callback.write_all(&header).unwrap();
            callback.flush().unwrap();
            close_callback_rx.recv().unwrap();
        });

        let mut transport = CallbackTransport::connect(
            CallbackTransportConfig::new(
                address,
                "listener-poll",
                "127.0.0.1",
                45678,
                "callback-session",
            )
            .with_timeouts(Duration::from_secs(2), Duration::from_secs(2)),
        )
        .unwrap();

        control_ready_rx.recv().unwrap();
        let idle = transport.poll_once().unwrap();
        assert_eq!(idle.control_command, None);
        assert_eq!(idle.callback, None);

        create_tx.send(()).unwrap();
        create_written_rx.recv().unwrap();
        let created = transport.poll_once().unwrap();
        assert_eq!(
            created.control_command,
            Some(BisocketCommand::CreateCallbackSocket)
        );
        assert_eq!(created.callback, None);
        assert!(transport.has_callback_socket());

        close_callback_tx.send(()).unwrap();
        transport.shutdown();
        server.join().unwrap();
    }

    #[test]
    fn reconnect_control_reuses_listener_identity_and_preserves_dispatcher() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (mut first, _) = listener.accept().unwrap();
            assert_eq!(read_action(&mut first), (2, "listener-reconnect".into()));

            let mut byte = [0u8; 1];
            assert_eq!(first.read(&mut byte).unwrap(), 0);

            let (mut second, _) = listener.accept().unwrap();
            assert_eq!(read_action(&mut second), (3, "listener-reconnect".into()));
            second.write_all(&[1]).unwrap();
            second.flush().unwrap();
            assert_eq!(second.read(&mut byte).unwrap(), 0);
        });

        let mut transport = CallbackTransport::connect(
            CallbackTransportConfig::new(
                address,
                "listener-reconnect",
                "127.0.0.1",
                45678,
                "callback-session",
            )
            .with_timeouts(Duration::from_secs(2), Duration::from_secs(2)),
        )
        .unwrap();
        assert_eq!(transport.expected_message_id(), 1);

        transport.reconnect_control().unwrap();
        assert_eq!(transport.expected_message_id(), 1);
        assert_eq!(
            transport.receive_control_command().unwrap(),
            BisocketCommand::Ping
        );

        transport.shutdown();
        server.join().unwrap();
    }

    #[test]
    fn server_requested_callback_socket_replacement_preserves_dispatcher_order() {
        use crate::callback::CallbackEnvelope;
        use crate::callback_dispatch::CallbackDispatchDisposition;
        use bytes::Bytes;
        use xmage_java_ser::ObjectGraph;

        fn callback(message_id: i32) -> DecodedClientCallback {
            DecodedClientCallback {
                envelope: CallbackEnvelope::new(
                    "GAME_SELECT",
                    message_id,
                    None,
                    Bytes::from_static(b"callback"),
                    None,
                ),
                payload_graph: ObjectGraph::default(),
                payload_node: None,
                payload_was_compressed: false,
                decompressed_payload_bytes: 0,
            }
        }

        fn accept_callback_socket(listener: &TcpListener) -> TcpStream {
            let (mut callback, _) = listener.accept().unwrap();
            assert_eq!(read_action(&mut callback), (4, "listener-replace".into()));
            let mut header = [0u8; 4];
            callback.read_exact(&mut header).unwrap();
            assert_eq!(header, [0xac, 0xed, 0x00, 0x05]);
            callback.write_all(&header).unwrap();
            callback.flush().unwrap();
            callback
        }

        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();
        let (first_ready_tx, first_ready_rx) = mpsc::channel();
        let (replace_tx, replace_rx) = mpsc::channel();
        let (replacement_seen_tx, replacement_seen_rx) = mpsc::channel();

        let server = thread::spawn(move || {
            let (mut control, _) = listener.accept().unwrap();
            assert_eq!(read_action(&mut control), (2, "listener-replace".into()));

            control.write_all(&[4]).unwrap();
            control.flush().unwrap();
            let mut first_callback = accept_callback_socket(&listener);
            first_ready_tx.send(()).unwrap();

            replace_rx.recv().unwrap();
            control.write_all(&[4]).unwrap();
            control.flush().unwrap();
            let mut second_callback = accept_callback_socket(&listener);

            let mut byte = [0u8; 1];
            assert_eq!(first_callback.read(&mut byte).unwrap(), 0);
            replacement_seen_tx.send(()).unwrap();

            // The replacement remains live until the owner shuts down the
            // transport; the control peer is closed after its callback socket.
            assert_eq!(second_callback.read(&mut byte).unwrap(), 0);
            assert_eq!(control.read(&mut byte).unwrap(), 0);
        });

        let mut transport = CallbackTransport::connect(
            CallbackTransportConfig::new(
                address,
                "listener-replace",
                "127.0.0.1",
                45678,
                "callback-session",
            )
            .with_timeouts(Duration::from_secs(2), Duration::from_secs(2)),
        )
        .unwrap();

        assert_eq!(
            transport.receive_control_command().unwrap(),
            BisocketCommand::CreateCallbackSocket
        );
        first_ready_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("first callback socket was not established");

        // Buffer message 2 while message 1 is missing. Socket replacement must
        // not discard either the retained callback or its ordering cursor.
        assert!(matches!(
            transport.dispatcher.offer(callback(2)).unwrap().disposition,
            CallbackDispatchDisposition::Buffered { missing_id: 1 }
        ));
        assert_eq!(transport.expected_message_id(), 1);
        assert_eq!(transport.pending_len(), 1);

        replace_tx.send(()).unwrap();
        assert_eq!(
            transport.receive_control_command().unwrap(),
            BisocketCommand::CreateCallbackSocket
        );
        replacement_seen_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("old callback socket was not closed after replacement");
        assert!(transport.has_callback_socket());
        assert_eq!(transport.pending_len(), 1);
        assert_eq!(transport.expected_message_id(), 1);

        let released = transport.dispatcher.offer(callback(1)).unwrap();
        assert_eq!(
            released.disposition,
            CallbackDispatchDisposition::Ready { released: 2 }
        );
        assert_eq!(
            transport.pop_ready().unwrap().envelope.message_id(),
            1
        );
        assert_eq!(
            transport.pop_ready().unwrap().envelope.message_id(),
            2
        );
        assert_eq!(transport.expected_message_id(), 3);

        transport.shutdown();
        server.join().unwrap();
    }

    #[test]
    fn callback_socket_must_be_requested_before_receiving_events() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();
        let server = thread::spawn(move || {
            let (mut control, _) = listener.accept().unwrap();
            let _ = read_action(&mut control);
        });

        let mut transport = CallbackTransport::connect(
            CallbackTransportConfig::new(
                address,
                "listener-not-ready",
                "127.0.0.1",
                45678,
                "callback-session",
            )
            .with_timeouts(Duration::from_secs(2), Duration::from_secs(2)),
        )
        .unwrap();

        assert!(matches!(
            transport.receive_one(),
            Err(CallbackTransportError::CallbackSocketNotReady)
        ));
        transport.shutdown();
        server.join().unwrap();
    }

    #[test]
    fn lease_schedule_handles_an_extreme_server_period_without_panicking() {
        let lease = CallbackLease::new(
            "lease-session",
            "lease-pinger",
            "callback-session",
            i64::MAX,
        );
        let now = Instant::now();

        // The platform clock may represent this deadline (Linux does) or
        // reject it (some Apple clocks do). Both outcomes must be non-panicking.
        if let Ok(schedule) = CallbackLeaseSchedule::new(&lease, now) {
            assert!(schedule.deadline() >= now);
        }
    }

    #[test]
    fn lease_deadline_arithmetic_returns_an_error_instead_of_panicking() {
        let now = Instant::now();
        assert!(checked_deadline(now, Duration::MAX).is_err());

        let lease = CallbackLease::new("lease-session", "lease-pinger", "callback-session", 5_000);
        let mut schedule = CallbackLeaseSchedule::new(&lease, now).unwrap();
        let original_deadline = schedule.deadline();

        assert!(schedule.defer_retry(now, Duration::MAX).is_err());
        assert_eq!(schedule.deadline(), original_deadline);
    }

    #[test]
    fn lease_schedule_uses_monotonic_deadlines_and_server_interval() {
        let lease = CallbackLease::new("lease-session", "lease-pinger", "callback-session", 2_500);
        let start = Instant::now();
        let mut schedule = CallbackLeaseSchedule::new(&lease, start).unwrap();

        assert_eq!(schedule.interval(), Duration::from_millis(2_500));
        assert_eq!(schedule.deadline(), start + Duration::from_millis(2_500));
        assert!(!schedule.is_due(start + Duration::from_millis(2_499)));
        assert!(schedule.is_due(start + Duration::from_millis(2_500)));
        schedule
            .mark_renewed(start + Duration::from_millis(2_600))
            .unwrap();
        assert_eq!(schedule.deadline(), start + Duration::from_millis(5_100));
        schedule
            .defer_retry(
                start + Duration::from_millis(5_200),
                Duration::from_millis(250),
            )
            .unwrap();
        assert_eq!(schedule.deadline(), start + Duration::from_millis(5_450));
    }
}
