//! A serialized request/response channel for an already-established MageServer session.
//!
//! This is intentionally not the complete XMage login or Bisocket client. It
//! owns one primary RPC socket and one server session ID. Callback/control
//! sockets, invoker pools, lease pings, reconnect and login negotiation are
//! managed by higher layers planned for the client core.

use std::fmt;
use std::net::SocketAddr;
use std::time::Duration;

use xmage_java_ser::{ObjectGraph, ValueNode};
use xmage_jboss_remoting::{
    ConnectionError, InvocationBuilder, InvocationResponseView, RemotingConnection, RemotingRecord,
    RpcArgument, WireError, decode_invocation_response,
};

const DEFAULT_REQUEST_METADATA: &[(&str, &str)] = &[
    ("writeTimeout", "10000"),
    ("generalizeSocketException", "true"),
];

#[derive(Debug)]
pub enum RpcError {
    Connection(ConnectionError),
    Wire(WireError),
    ServerClosed,
    SessionIdMismatch { expected: String, actual: String },
}

impl fmt::Display for RpcError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Connection(error) => write!(formatter, "{error}"),
            Self::Wire(error) => write!(formatter, "{error}"),
            Self::ServerClosed => formatter.write_str("XMage closed the RPC connection"),
            Self::SessionIdMismatch { expected, actual } => write!(
                formatter,
                "XMage response belongs to session {actual}, expected {expected}"
            ),
        }
    }
}

impl std::error::Error for RpcError {}

impl From<ConnectionError> for RpcError {
    fn from(value: ConnectionError) -> Self {
        Self::Connection(value)
    }
}

impl From<WireError> for RpcError {
    fn from(value: WireError) -> Self {
        Self::Wire(value)
    }
}

/// Decoded response together with the lossless object graph that owns its
/// result and payload NodeIds. Unknown result DTOs remain inspectable.
#[derive(Clone, Debug)]
pub struct RpcResponse {
    pub graph: ObjectGraph,
    pub envelope: InvocationResponseView,
}

impl RpcResponse {
    pub fn is_exception(&self) -> bool {
        self.envelope.is_exception
    }

    pub fn result(&self) -> Option<xmage_java_ser::NodeId> {
        self.envelope.result
    }

    pub fn payload(&self) -> Option<xmage_java_ser::NodeId> {
        self.envelope.payload
    }

    pub fn result_string(&self) -> Option<String> {
        let node = self.result()?;
        match self.graph.node(node)? {
            ValueNode::String(value) => value.try_to_string(),
            _ => None,
        }
    }
}

/// One primary MageServer request/response socket.
///
/// All calls require a mutable borrow, guaranteeing that only one RPC is in
/// flight on this connection. Pooling and multiplexing are deliberately
/// separate.
pub struct MageServerRpcSession {
    connection: RemotingConnection,
    session_id: String,
    request_metadata: Vec<(String, String)>,
}

impl MageServerRpcSession {
    /// Attach an already-handshaken connection to an existing XMage session.
    pub fn new(connection: RemotingConnection, session_id: impl Into<String>) -> Self {
        let request_metadata = DEFAULT_REQUEST_METADATA
            .iter()
            .map(|(key, value)| ((*key).to_owned(), (*value).to_owned()))
            .collect();
        Self {
            connection,
            session_id: session_id.into(),
            request_metadata,
        }
    }

    pub fn with_request_metadata(
        connection: RemotingConnection,
        session_id: impl Into<String>,
        request_metadata: Vec<(String, String)>,
    ) -> Self {
        Self {
            connection,
            session_id: session_id.into(),
            request_metadata,
        }
    }

    pub fn session_id(&self) -> &str {
        &self.session_id
    }

    pub fn peer_addr(&self) -> Option<SocketAddr> {
        self.connection.peer_addr()
    }

    pub fn set_read_timeout(&self, timeout: Option<Duration>) -> std::io::Result<()> {
        self.connection.set_read_timeout(timeout)
    }

    pub fn set_write_timeout(&self, timeout: Option<Duration>) -> std::io::Result<()> {
        self.connection.set_write_timeout(timeout)
    }

    /// Invoke a MageServer method using the pinned generated method signature.
    /// Use call_with_builder when arguments include a DTO node created by the
    /// same InvocationBuilder (for example MageVersion during connectUser).
    pub fn call(
        &mut self,
        method_name: &str,
        parameters: &[RpcArgument],
    ) -> Result<RpcResponse, RpcError> {
        self.call_with_builder(InvocationBuilder::new(), method_name, parameters)
    }

    /// Invoke a method with a caller-prepared builder so complex Java DTO
    /// arguments can be created and referenced in the same object graph.
    pub fn call_with_builder(
        &mut self,
        builder: InvocationBuilder,
        method_name: &str,
        parameters: &[RpcArgument],
    ) -> Result<RpcResponse, RpcError> {
        let message = builder.build_mage_server_call_from_catalog(
            method_name,
            parameters,
            &self.session_id,
            &self.request_metadata,
        )?;
        message.send(&mut self.connection)?;

        match self.connection.receive_record()? {
            RemotingRecord::Closing { .. } => Err(RpcError::ServerClosed),
            RemotingRecord::Message {
                payload, decoded, ..
            } => {
                let envelope = decode_invocation_response(&decoded.graph, payload)?;

                if let Some(actual) = envelope.session_id.as_deref()
                    && actual != self.session_id
                {
                    return Err(RpcError::SessionIdMismatch {
                        expected: self.session_id.clone(),
                        actual: actual.to_owned(),
                    });
                }

                Ok(RpcResponse {
                    graph: decoded.graph,
                    envelope,
                })
            }
        }
    }

    /// Send the JBoss closing marker and close this one primary RPC socket.
    pub fn close(&mut self) -> Result<(), RpcError> {
        self.connection.send_closing()?;
        self.connection.shutdown();
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;
    use std::thread;
    use xmage_java_ser::JavaString;
    use xmage_jboss_remoting::InvocationBuilder;

    fn limits() -> xmage_java_ser::DecodeLimits {
        xmage_java_ser::DecodeLimits::default()
    }

    #[test]
    fn calls_mageserver_over_persistent_remoting_connection() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();

            let request = connection.receive_record().unwrap();
            let RemotingRecord::Message {
                payload, decoded, ..
            } = request
            else {
                panic!("expected MageServer InvocationRequest");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            assert_eq!(request.session_id.as_deref(), Some("rpc-test-session"));
            assert_eq!(
                request.subsystem.as_deref(),
                Some("MAGE.INTERFACES.MAGESERVER")
            );

            let mut builder = InvocationBuilder::new();
            let result = builder.add_string("pong").unwrap();
            let response = builder
                .build_response(Some("rpc-test-session"), false, Some(result), None)
                .unwrap();
            response.send(&mut connection).unwrap();
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "rpc-test-session");

        let response = session
            .call(
                "ping",
                &[
                    RpcArgument::String("player".into()),
                    RpcArgument::String("session".into()),
                ],
            )
            .unwrap();

        assert!(!response.is_exception());
        assert_eq!(response.result_string().as_deref(), Some("pong"));

        server.join().unwrap();
    }

    #[test]
    fn rejects_response_for_a_different_session_id() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();
            let _ = connection.receive_record().unwrap();

            let mut builder = InvocationBuilder::new();
            let result = builder.add_string("pong").unwrap();
            let response = builder
                .build_response(Some("wrong-session"), false, Some(result), None)
                .unwrap();
            response.send(&mut connection).unwrap();
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "expected-session");

        let error = session
            .call(
                "ping",
                &[
                    RpcArgument::String("player".into()),
                    RpcArgument::String("session".into()),
                ],
            )
            .unwrap_err();
        assert!(matches!(error, RpcError::SessionIdMismatch { .. }));
        server.join().unwrap();
    }
}
