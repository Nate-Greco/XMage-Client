//! Application-owned XMage session runtime.
//!
//! A single RPC worker serializes every MageServer request. The owning runtime
//! thread remains free to poll both Bisocket callback channels, advance message
//! gap deadlines, and schedule lease renewals. No async runtime is required.
//! Callers should invoke poll_at regularly from their event loop.
//!
//! Explicit shutdown removes the listener -> closes local callback sockets ->
//! disconnects ClientHolder/lease -> closes the primary RPC stream when that
//! stream is still usable. Ambiguous exchanges skip further RPC cleanup and
//! let the server-side lease expire. Dropping the runtime only closes local
//! callback sockets and releases the worker channel.

use std::io;
use std::sync::mpsc::{self, Receiver, SyncSender, TryRecvError, TrySendError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use xmage_jboss_remoting::{BisocketError, InvocationBuilder, RpcArgument};

use crate::callback_decode::{CallbackReceiveError, DecodedClientCallback};
use crate::callback_dispatch::{
    CallbackDispatchError, CallbackDispatchResult, CallbackGapResult, CallbackPollError,
};
use crate::callback_order::ReorderError;
use crate::callback_transport::{
    CallbackLeaseSchedule, CallbackTransportError, CallbackTransportPoll, LeaseScheduleError,
};
use crate::events::ClientEvent;
use crate::session::{
    CallbackLease, CallbackTransportRegistration, ConnectedUserSession, MageServerRpcSession,
    RpcError, RpcResponse,
};

/// Callback session marker used by the original client when disconnecting but
/// retaining tables and games until the server's normal inactivity timeout.
const KEEP_MY_OLD_SESSION_ID: &str = "keep_my_old_session";

fn shutdown_callback_session_id<'a>(callback_session_id: &'a str, keep_games_active: bool) -> &'a str {
    if keep_games_active {
        KEEP_MY_OLD_SESSION_ID
    } else {
        callback_session_id
    }
}

/// Schema-pinned color choices accepted by MageServer.sendPlayerManaType.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ManaType {
    Black,
    Blue,
    Green,
    Red,
    White,
    Generic,
    Colorless,
}

impl ManaType {
    pub const fn java_constant(self) -> &'static str {
        match self {
            Self::Black => "BLACK",
            Self::Blue => "BLUE",
            Self::Green => "GREEN",
            Self::Red => "RED",
            Self::White => "WHITE",
            Self::Generic => "GENERIC",
            Self::Colorless => "COLORLESS",
        }
    }

    pub fn from_java_constant(value: &str) -> Option<Self> {
        match value {
            "BLACK" => Some(Self::Black),
            "BLUE" => Some(Self::Blue),
            "GREEN" => Some(Self::Green),
            "RED" => Some(Self::Red),
            "WHITE" => Some(Self::White),
            "GENERIC" => Some(Self::Generic),
            "COLORLESS" => Some(Self::Colorless),
            _ => None,
        }
    }
}

const RPC_QUEUE_CAPACITY: usize = 1;
const RPC_CONTROL_QUEUE_CAPACITY: usize = 4;
const RPC_PRIORITY_POLL_INTERVAL: Duration = Duration::from_millis(10);
const RPC_QUEUE_BUSY_RETRY: Duration = Duration::from_millis(50);

/// Retry and gap policy for one active user session.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct SessionRuntimeConfig {
    /// How long to wait before explicitly skipping a missing callback ID.
    pub callback_gap_timeout: Duration,
    /// First retry delay after a transient lease-renewal failure.
    pub lease_retry_initial: Duration,
    /// Upper bound for exponential lease-renewal backoff.
    pub lease_retry_max: Duration,
    /// Number of transient retries after the initial renewal failure.
    pub max_lease_retry_attempts: u32,
    /// First delay before retrying callback-channel recovery.
    pub callback_recovery_retry_initial: Duration,
    /// Maximum delay between callback-channel recovery attempts.
    pub callback_recovery_retry_max: Duration,
    /// Number of transient callback recovery retries after the initial attempt.
    pub max_callback_recovery_retries: u32,
}

impl Default for SessionRuntimeConfig {
    fn default() -> Self {
        Self {
            callback_gap_timeout: Duration::from_secs(2),
            lease_retry_initial: Duration::from_millis(250),
            lease_retry_max: Duration::from_secs(2),
            max_lease_retry_attempts: 5,
            callback_recovery_retry_initial: Duration::from_millis(250),
            callback_recovery_retry_max: Duration::from_secs(4),
            max_callback_recovery_retries: 5,
        }
    }
}

impl SessionRuntimeConfig {
    pub fn with_callback_gap_timeout(mut self, timeout: Duration) -> Self {
        self.callback_gap_timeout = timeout;
        self
    }

    pub fn with_lease_retry(
        mut self,
        initial: Duration,
        maximum: Duration,
        max_attempts: u32,
    ) -> Self {
        self.lease_retry_initial = initial;
        self.lease_retry_max = maximum.max(initial);
        self.max_lease_retry_attempts = max_attempts;
        self
    }

    pub fn with_callback_recovery_retry(
        mut self,
        initial: Duration,
        maximum: Duration,
        max_retries: u32,
    ) -> Self {
        self.callback_recovery_retry_initial = initial.max(Duration::from_millis(1));
        self.callback_recovery_retry_max = maximum.max(self.callback_recovery_retry_initial);
        self.max_callback_recovery_retries = max_retries;
        self
    }

    fn retry_delay(self, attempt: u32) -> Duration {
        let exponent = attempt.saturating_sub(1).min(31);
        let multiplier = 1u32.checked_shl(exponent).unwrap_or(u32::MAX);
        self.lease_retry_initial
            .max(Duration::from_millis(1))
            .saturating_mul(multiplier)
            .min(self.lease_retry_max.max(Duration::from_millis(1)))
    }

    fn callback_recovery_retry_delay(self, retry: u32) -> Duration {
        let exponent = retry.saturating_sub(1).min(31);
        let multiplier = 1u32.checked_shl(exponent).unwrap_or(u32::MAX);
        self.callback_recovery_retry_initial
            .max(Duration::from_millis(1))
            .saturating_mul(multiplier)
            .min(
                self.callback_recovery_retry_max
                    .max(Duration::from_millis(1)),
            )
    }
}

/// High-level classification of a primary RPC failure.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum RuntimeRpcFailureClass {
    /// The RPC may be retried after a bounded delay on the same connection.
    Transient,
    /// The primary connection or authenticated session must be rebuilt.
    ReconnectRequired,
    /// The request or protocol state is invalid and automatic retry is unsafe.
    Terminal,
}

/// Classify errors without guessing that a failed network request is safe to replay.
pub fn classify_rpc_failure(error: &RpcError) -> RuntimeRpcFailureClass {
    match error {
        // Every failed primary exchange is treated as ambiguous: even a
        // WouldBlock/Interrupted error can follow a partial write or read.
        RpcError::ServerClosed | RpcError::Connection(_) => {
            RuntimeRpcFailureClass::ReconnectRequired
        }
        RpcError::AuthenticationRejected | RpcError::VersionMismatch { .. } => {
            RuntimeRpcFailureClass::Terminal
        }
        RpcError::CallbackRegistrationCleanupFailed { cleanup, .. } => {
            classify_rpc_failure(cleanup)
        }
        RpcError::CallbackRegistrationIncomplete { failure, .. } => {
            classify_rpc_failure(failure)
        }
        RpcError::ServerException { .. }
        | RpcError::InvalidServerState
        | RpcError::InvalidBooleanResult { .. }
        | RpcError::SessionIdMismatch { .. }
        | RpcError::Wire(_)
        | RpcError::Bisocket(_) => RuntimeRpcFailureClass::Terminal,
    }
}

/// Runtime lifecycle. Reconnect is explicit because it requires fresh credentials.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub enum SessionRuntimeLifecycle {
    #[default]
    Active,
    CallbackNeedsRecovery,
    ReconnectRequired,
    Failed,
    ShuttingDown,
    Closed,
}

/// Result of one bounded callback-channel recovery attempt.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum CallbackRecoveryEvent {
    /// Recovery is waiting for its scheduled retry deadline.
    NotDue { retry_at: Instant },
    /// The callback stream-open RPC has been queued and is still being processed.
    InProgress,
    /// The control channel and listener registration were re-established.
    Recovered,
    /// A transient failure was classified and a retry was scheduled.
    RetryScheduled {
        attempt: u32,
        retry_at: Instant,
        error: String,
    },
    /// The primary RPC connection or authenticated session must be rebuilt.
    ReconnectRequired { error: String },
    /// The failure is not safe to retry on the current session.
    TerminalFailure { error: String },
    /// All configured callback-channel retries have been consumed.
    RetriesExhausted { attempts: u32, error: String },
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum CallbackRecoveryFailureClass {
    Transient,
    ReconnectRequired,
    Terminal,
}

/// Lease-renewal transition emitted by a runtime poll.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum LeaseRenewalEvent {
    Started,
    Succeeded,
    RetryScheduled {
        attempt: u32,
        retry_at: Instant,
        error: String,
    },
    ReconnectRequired {
        error: String,
    },
    TerminalFailure {
        error: String,
    },
    RetriesExhausted {
        attempts: u32,
        error: String,
    },
}

/// Results from one runtime poll. Application callbacks remain available through
/// pop_ready_callback so the UI can drain them at its own pace.
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct SessionRuntimePoll {
    pub callback_transport: CallbackTransportPoll,
    pub skipped_gap: Option<CallbackGapResult>,
    pub lease_renewal: Option<LeaseRenewalEvent>,
    pub lifecycle: SessionRuntimeLifecycle,
}

/// Error while starting or operating a session runtime.
#[derive(Debug)]
pub enum SessionRuntimeError {
    InvalidSessionOwnership,
    InvalidLifecycle(SessionRuntimeLifecycle),
    CallbackTransport(CallbackTransportError),
    LeaseSchedule(LeaseScheduleError),
    CallbackSocketRecovery(BisocketError),
    CallbackRecoveryPending { retry_at: Instant, message: String },
    CallbackRecoveryStopped(String),
    Reorder(ReorderError),
    Rpc(RpcError),
    RpcQueueFull,
    RpcWorkerStopped,
    RpcWorkerRequest(String),
}

impl std::fmt::Display for SessionRuntimeError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::InvalidSessionOwnership => formatter.write_str(
                "connected callback transport and callback lease do not belong to the same registered session",
            ),
            Self::InvalidLifecycle(state) => {
                write!(formatter, "session runtime cannot perform this operation in state {state:?}")
            }
            Self::CallbackTransport(error) => write!(formatter, "callback transport: {error}"),
            Self::LeaseSchedule(error) => write!(formatter, "callback lease schedule: {error}"),
            Self::CallbackSocketRecovery(error) => {
                write!(formatter, "callback socket recovery: {error}")
            }
            Self::CallbackRecoveryPending { retry_at, message } => {
                write!(formatter, "callback recovery retry pending at {retry_at:?}: {message}")
            }
            Self::CallbackRecoveryStopped(message) => {
                write!(formatter, "callback recovery stopped: {message}")
            }
            Self::Reorder(error) => write!(formatter, "callback reorder: {error:?}"),
            Self::Rpc(error) => write!(formatter, "MageServer RPC: {error}"),
            Self::RpcQueueFull => formatter.write_str("the serialized MageServer RPC queue is busy"),
            Self::RpcWorkerStopped => formatter.write_str("the MageServer RPC worker has stopped"),
            Self::RpcWorkerRequest(message) => write!(formatter, "MageServer RPC worker request: {message}"),
        }
    }
}

impl std::error::Error for SessionRuntimeError {}

impl From<LeaseScheduleError> for SessionRuntimeError {
    fn from(value: LeaseScheduleError) -> Self {
        Self::LeaseSchedule(value)
    }
}

impl From<CallbackTransportError> for SessionRuntimeError {
    fn from(value: CallbackTransportError) -> Self {
        Self::CallbackTransport(value)
    }
}

impl From<BisocketError> for SessionRuntimeError {
    fn from(value: BisocketError) -> Self {
        Self::CallbackSocketRecovery(value)
    }
}

impl From<RpcError> for SessionRuntimeError {
    fn from(value: RpcError) -> Self {
        Self::Rpc(value)
    }
}

/// Failure to move an authenticated connection into its runtime worker.
#[derive(Debug)]
pub enum SessionRuntimeStartError {
    InvalidSessionOwnership,
    LeaseSchedule {
        error: LeaseScheduleError,
        cleanup_errors: Vec<String>,
    },
    WorkerSpawn(io::Error),
}

impl std::fmt::Display for SessionRuntimeStartError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::InvalidSessionOwnership => formatter.write_str(
                "connected callback transport and callback lease do not belong to the same registered session",
            ),
            Self::LeaseSchedule { error, cleanup_errors } => {
                write!(formatter, "could not schedule callback lease renewal: {error}")?;
                for cleanup_error in cleanup_errors {
                    write!(formatter, "; cleanup: {cleanup_error}")?;
                }
                Ok(())
            }
            Self::WorkerSpawn(error) => write!(formatter, "could not start MageServer RPC worker: {error}"),
        }
    }
}

fn cleanup_unstarted_session(
    primary_rpc: &mut MageServerRpcSession,
    connected: &mut ConnectedUserSession,
    lease: &CallbackLease,
) -> Vec<String> {
    let mut errors = Vec::new();
    let listener_removed = match primary_rpc.remove_callback_listener(
        connected.callback_transport.listener_id(),
        connected.callback_transport.callback_session_id(),
    ) {
        Ok(response) => {
            if response.is_exception() {
                errors.push(format!(
                    "removeListener: {}",
                    response
                        .exception_summary()
                        .unwrap_or_else(|| "server returned an unspecified exception".to_owned())
                ));
            }
            true
        }
        Err(error) => {
            // A failed exchange may leave a late response on the persistent
            // stream. Do not issue another request that could consume it.
            errors.push(format!("removeListener: {error}"));
            false
        }
    };

    connected.callback_transport.shutdown();

    if listener_removed {
        match primary_rpc.disconnect_callback_lease(lease) {
            Ok((holder, lease_response)) => {
                if holder.is_exception() {
                    errors.push(format!(
                        "detach callback holder: {}",
                        holder
                            .exception_summary()
                            .unwrap_or_else(|| "server returned an unspecified exception".to_owned())
                    ));
                }
                if lease_response.is_exception() {
                    errors.push(format!(
                        "disconnect callback lease: {}",
                        lease_response
                            .exception_summary()
                            .unwrap_or_else(|| "server returned an unspecified exception".to_owned())
                    ));
                }
            }
            Err(error) => errors.push(format!("disconnect callback lease: {error}")),
        }
    } else {
        errors.push("lease disconnect skipped because removeListener response was ambiguous".into());
    }

    if let Err(error) = primary_rpc.close() {
        errors.push(format!("close primary RPC: {error}"));
    }
    errors
}

impl std::error::Error for SessionRuntimeStartError {}

/// A queued primary RPC. The response is returned without decoding away its
/// Java object graph, so callers can retain NodeIds and inspect unknown DTOs.
pub struct RpcCallHandle {
    receiver: Receiver<Result<RpcResponse, RpcError>>,
    completed: bool,
}

impl RpcCallHandle {
    /// Poll once for a response. A completed handle returns None on subsequent
    /// polls; callers should drop it after consuming its result.
    pub fn try_complete(
        &mut self,
    ) -> Result<Option<Result<RpcResponse, RpcError>>, SessionRuntimeError> {
        if self.completed {
            return Ok(None);
        }
        match self.receiver.try_recv() {
            Ok(result) => {
                self.completed = true;
                Ok(Some(result))
            }
            Err(TryRecvError::Empty) => Ok(None),
            Err(TryRecvError::Disconnected) => {
                self.completed = true;
                Err(SessionRuntimeError::RpcWorkerStopped)
            }
        }
    }

    pub fn wait(self) -> Result<RpcResponse, SessionRuntimeError> {
        self.receiver
            .recv()
            .map_err(|_| SessionRuntimeError::RpcWorkerStopped)?
            .map_err(SessionRuntimeError::Rpc)
    }
}

enum RpcCommand {
    Call {
        method: String,
        arguments: Vec<RpcArgument>,
        reply: mpsc::Sender<Result<RpcResponse, RpcError>>,
    },
    CallWithBuilder {
        builder: InvocationBuilder,
        method: String,
        arguments: Vec<RpcArgument>,
        reply: mpsc::Sender<Result<RpcResponse, RpcError>>,
    },
    ApplicationBarrier {
        reply: mpsc::Sender<()>,
    },
    RenewLease {
        lease: CallbackLease,
        timestamp_ms: u128,
        reply: mpsc::Sender<Result<Instant, RpcError>>,
    },
    RemoveListener {
        listener_id: String,
        callback_session_id: String,
        reply: mpsc::Sender<Result<RpcResponse, RpcError>>,
    },
    OpenCallbackStream {
        callback_session_id: String,
        reply: mpsc::Sender<Result<RpcResponse, RpcError>>,
    },
    DisconnectLease {
        lease: CallbackLease,
        reply: mpsc::Sender<Result<(), RpcError>>,
    },
    #[cfg(feature = "live-acceptance-fault-injection")]
    DisconnectPrimaryForLiveAcceptance,
    Close {
        reply: mpsc::Sender<Result<(), RpcError>>,
    },
}

fn server_response_result(operation: &'static str, response: RpcResponse) -> Result<(), RpcError> {
    if response.is_exception() {
        Err(RpcError::ServerException {
            operation,
            response: Box::new(response),
        })
    } else {
        Ok(())
    }
}

fn execute_rpc_command(session: &mut MageServerRpcSession, command: RpcCommand) -> bool {
    fn stop_after_ambiguous<T>(result: &Result<T, RpcError>) -> bool {
        result
            .as_ref()
            .is_err_and(RpcError::has_ambiguous_primary_exchange)
    }
    match command {
        RpcCommand::Call {
            method,
            arguments,
            reply,
        } => {
            let result = session.call(&method, &arguments);
            let stop = stop_after_ambiguous(&result);
            let _ = reply.send(result);
            if stop {
                return false;
            }
        }
        RpcCommand::CallWithBuilder {
            builder,
            method,
            arguments,
            reply,
        } => {
            let result = session.call_with_builder(builder, &method, &arguments);
            let stop = stop_after_ambiguous(&result);
            let _ = reply.send(result);
            if stop {
                return false;
            }
        }
        RpcCommand::ApplicationBarrier { reply } => {
            let _ = reply.send(());
        }
        RpcCommand::RenewLease {
            lease,
            timestamp_ms,
            reply,
        } => {
            let result = session
                .renew_callback_lease(&lease, timestamp_ms)
                .and_then(|response| server_response_result("$PING$", response))
                .map(|()| Instant::now());
            let stop = stop_after_ambiguous(&result);
            let _ = reply.send(result);
            if stop {
                return false;
            }
        }
        RpcCommand::RemoveListener {
            listener_id,
            callback_session_id,
            reply,
        } => {
            let result = session.remove_callback_listener(
                &listener_id,
                &callback_session_id,
            );
            let stop = stop_after_ambiguous(&result);
            let _ = reply.send(result);
            if stop {
                return false;
            }
        }
        RpcCommand::OpenCallbackStream {
            callback_session_id,
            reply,
        } => {
            let result = session.open_callback_stream(&callback_session_id);
            let stop = stop_after_ambiguous(&result);
            let _ = reply.send(result);
            if stop {
                return false;
            }
        }
        RpcCommand::DisconnectLease { lease, reply } => {
            let result =
                session
                    .disconnect_callback_lease(&lease)
                    .and_then(|(holder, lease_response)| {
                        server_response_result("ClientHolder disconnect", holder)?;
                        server_response_result("$DISCONNECT$", lease_response)
                    });
            let stop = stop_after_ambiguous(&result);
            let _ = reply.send(result);
            if stop {
                return false;
            }
        }
        #[cfg(feature = "live-acceptance-fault-injection")]
        RpcCommand::DisconnectPrimaryForLiveAcceptance => {
            session.disconnect_primary_for_live_acceptance();
        }
        RpcCommand::Close { reply } => {
            let _ = reply.send(session.close());
            return false;
        }
    }
    true
}

/// One serialized primary RPC worker. Runtime control operations are checked
/// before ordinary app calls, so a queued app request cannot jump ahead of a
/// lease renewal or recovery operation. An already-running RPC is not
/// preemptible; the RPC socket's configured I/O timeout bounds that interval.
fn drain_control_commands(
    session: &mut MageServerRpcSession,
    control_commands: &Receiver<RpcCommand>,
    control_open: &mut bool,
) -> bool {
    while *control_open {
        match control_commands.try_recv() {
            Ok(command) => {
                if !execute_rpc_command(session, command) {
                    return false;
                }
            }
            Err(TryRecvError::Disconnected) => *control_open = false,
            Err(TryRecvError::Empty) => break,
        }
    }
    true
}

/// Execute an application command only after draining every control command
/// that arrived while the worker was waiting for the application queue.
fn execute_application_command(
    session: &mut MageServerRpcSession,
    control_commands: &Receiver<RpcCommand>,
    control_open: &mut bool,
    command: RpcCommand,
) -> bool {
    drain_control_commands(session, control_commands, control_open)
        && execute_rpc_command(session, command)
}

fn run_rpc_worker(
    mut session: MageServerRpcSession,
    control_commands: Receiver<RpcCommand>,
    application_commands: Receiver<RpcCommand>,
) {
    let mut control_open = true;
    let mut application_open = true;

    loop {
        if !drain_control_commands(&mut session, &control_commands, &mut control_open) {
            break;
        }

        if application_open {
            match application_commands.recv_timeout(RPC_PRIORITY_POLL_INTERVAL) {
                Ok(command) => {
                    if !execute_application_command(
                        &mut session,
                        &control_commands,
                        &mut control_open,
                        command,
                    ) {
                        break;
                    }
                }
                Err(mpsc::RecvTimeoutError::Timeout) => {}
                Err(mpsc::RecvTimeoutError::Disconnected) => application_open = false,
            }
        } else if control_open {
            match control_commands.recv() {
                Ok(command) => {
                    if !execute_rpc_command(&mut session, command) {
                        break;
                    }
                }
                Err(_) => break,
            }
        } else {
            break;
        }
    }
}
/// One active XMage session.
///
/// Move the MageServerRpcSession and ConnectedUserSession into this type after
/// callback-first login and lease bootstrap. All subsequent primary RPCs must
/// go through call/call_with_builder so the RPC socket remains single-owner.
pub struct SessionRuntime {
    connected: Option<ConnectedUserSession>,
    lease: CallbackLease,
    lease_schedule: CallbackLeaseSchedule,
    config: SessionRuntimeConfig,
    lifecycle: SessionRuntimeLifecycle,
    primary_rpc_usable: bool,
    rpc_commands: SyncSender<RpcCommand>,
    rpc_control_commands: SyncSender<RpcCommand>,
    rpc_worker: Option<JoinHandle<()>>,
    renewal_in_flight: Option<Receiver<Result<Instant, RpcError>>>,
    /// Reply from the serialized RPC worker while callback stream recovery is pending.
    callback_stream_open_in_flight: Option<Receiver<Result<RpcResponse, RpcError>>>,
    renewal_attempts: u32,
    callback_recovery_attempts: u32,
    callback_recovery_retry_at: Option<Instant>,
    gap_deadline_expected: Option<i64>,
    gap_deadline: Option<Instant>,
}

impl SessionRuntime {
    /// The final argument is the monotonic instant when the initial callback
    /// lease $PING$ succeeded. It can be earlier than the end of callback-first
    /// login; passing the original instant prevents a slow login from delaying
    /// the first renewal beyond the server-negotiated lease period.
    pub fn start(
        mut primary_rpc: MageServerRpcSession,
        mut connected: ConnectedUserSession,
        lease: CallbackLease,
        config: SessionRuntimeConfig,
        lease_established_at: Instant,
    ) -> Result<Self, SessionRuntimeStartError> {
        // The server creates action-4 callback sockets lazily when it has
        // a callback to deliver. Listener registration and the action-2 control
        // channel are sufficient ownership proof when the runtime starts.
        if !connected.callback_transport.listener_registered()
            || connected.callback_transport.callback_session_id() != lease.callback_session_id()
            || primary_rpc.session_id() != lease.callback_session_id()
        {
            return Err(SessionRuntimeStartError::InvalidSessionOwnership);
        }

        // Validate the first deadline before starting a worker or moving the
        // primary socket. Server-provided lease periods must never panic clock math.
        let lease_schedule = match CallbackLeaseSchedule::new(&lease, lease_established_at) {
            Ok(schedule) => schedule,
            Err(error) => {
                let cleanup_errors =
                    cleanup_unstarted_session(&mut primary_rpc, &mut connected, &lease);
                return Err(SessionRuntimeStartError::LeaseSchedule {
                    error,
                    cleanup_errors,
                });
            }
        };
        let (command_tx, command_rx) = mpsc::sync_channel(RPC_QUEUE_CAPACITY);
        let (control_tx, control_rx) = mpsc::sync_channel(RPC_CONTROL_QUEUE_CAPACITY);
        let worker = thread::Builder::new()
            .name("xmage-mageserver-rpc".to_owned())
            .spawn(move || run_rpc_worker(primary_rpc, control_rx, command_rx))
            .map_err(SessionRuntimeStartError::WorkerSpawn)?;

        Ok(Self {
            connected: Some(connected),
            lease_schedule,
            lease,
            config,
            lifecycle: SessionRuntimeLifecycle::Active,
            primary_rpc_usable: true,
            rpc_commands: command_tx,
            rpc_control_commands: control_tx,
            rpc_worker: Some(worker),
            renewal_in_flight: None,
            callback_stream_open_in_flight: None,
            renewal_attempts: 0,
            callback_recovery_attempts: 0,
            callback_recovery_retry_at: None,
            gap_deadline_expected: None,
            gap_deadline: None,
        })
    }

    pub fn lifecycle(&self) -> SessionRuntimeLifecycle {
        self.lifecycle
    }

    /// Stop normal callback polling after an unrecoverable dispatch failure.
    /// The application must rebuild the authenticated session; continuing would
    /// silently move past a callback that could not be placed in message order.
    pub fn mark_failed(&mut self) {
        self.lifecycle = SessionRuntimeLifecycle::Failed;
        self.callback_recovery_retry_at = None;
        self.gap_deadline_expected = None;
        self.gap_deadline = None;
    }

    /// The serialized RPC worker is the sole owner of the primary stream.
    /// Once it exits, callers must rebuild the session rather than treating
    /// its disconnected response channels as callback-dispatch failures.
    pub fn mark_rpc_worker_stopped(&mut self) {
        if !matches!(
            self.lifecycle,
            SessionRuntimeLifecycle::Failed
                | SessionRuntimeLifecycle::ShuttingDown
                | SessionRuntimeLifecycle::Closed
        ) {
            self.lifecycle = SessionRuntimeLifecycle::ReconnectRequired;
        }
        self.primary_rpc_usable = false;
        self.callback_stream_open_in_flight = None;
        self.callback_recovery_retry_at = None;
        self.gap_deadline_expected = None;
        self.gap_deadline = None;
    }

    /// Verify that XMage still recognizes the authenticated player session
    /// after callback-channel recovery. MageServer.ping extends the user
    /// session and is distinct from JBoss's internal ClientHolder lease ping.
    #[cfg(feature = "live-acceptance-fault-injection")]
    pub fn queue_player_session_validation_for_live_acceptance(
        &self,
        player_session_id: &str,
    ) -> Result<RpcCallHandle, SessionRuntimeError> {
        self.call(
            "ping",
            vec![
                RpcArgument::String(player_session_id.to_owned()),
                RpcArgument::String("xmage-live-acceptance-recovery-check".to_owned()),
            ],
        )
    }

    /// Inject an abrupt action-2 disconnect in the manual live-acceptance build.
    #[cfg(feature = "live-acceptance-fault-injection")]
    pub fn disconnect_callback_control_for_live_acceptance(&mut self) {
        self.connected
            .as_mut()
            .expect("runtime owns connected session")
            .callback_transport
            .disconnect_control_for_live_acceptance();
    }

    /// Close the primary socket on its owning worker so the next lease renewal
    /// observes a real transport failure and transitions to ReconnectRequired.
    #[cfg(feature = "live-acceptance-fault-injection")]
    pub fn disconnect_primary_for_live_acceptance(&self) -> Result<(), SessionRuntimeError> {
        self.ensure_active()?;
        self.rpc_control_commands
            .try_send(RpcCommand::DisconnectPrimaryForLiveAcceptance)
            .map_err(|error| match error {
                TrySendError::Full(_) => SessionRuntimeError::RpcQueueFull,
                TrySendError::Disconnected(_) => SessionRuntimeError::RpcWorkerStopped,
            })
    }

    pub fn lease(&self) -> &CallbackLease {
        &self.lease
    }

    pub fn login(&self) -> &crate::session::UserLoginResult {
        &self
            .connected
            .as_ref()
            .expect("runtime owns connected session")
            .login
    }

    pub fn callback_registration(&self) -> &CallbackTransportRegistration {
        &self
            .connected
            .as_ref()
            .expect("runtime owns connected session")
            .callback_registration
    }

    pub fn callback_transport(&self) -> &crate::callback_transport::CallbackTransport {
        &self
            .connected
            .as_ref()
            .expect("runtime owns connected session")
            .callback_transport
    }

    pub fn queued_callbacks(&self) -> usize {
        self.callback_transport().queued_len()
    }

    pub fn queued_graph_bytes(&self) -> usize {
        self.callback_transport().queued_graph_bytes()
    }

    pub fn ready_callbacks(&self) -> usize {
        self.callback_transport().ready_len()
    }

    pub fn pending_callbacks(&self) -> usize {
        self.callback_transport().pending_len()
    }

    pub fn expected_message_id(&self) -> i64 {
        self.callback_transport().expected_message_id()
    }

    pub fn pop_ready_callback(&mut self) -> Option<DecodedClientCallback> {
        self.connected
            .as_mut()
            .and_then(|connected| connected.callback_transport.pop_ready())
    }

    /// Pop one callback and project its stable fields into a typed application
    /// event. The ClientEvent retains the original callback bytes and graph.
    pub fn pop_ready_event(&mut self) -> Option<ClientEvent> {
        self.pop_ready_callback().map(ClientEvent::from_callback)
    }

    /// Drain at most max_events ready callbacks as typed application events.
    /// The upper bound lets the UI cap work per frame and avoid starving input.
    pub fn drain_ready_events(&mut self, max_events: usize) -> Vec<ClientEvent> {
        let mut events = Vec::with_capacity(max_events.min(self.ready_callbacks()));
        for _ in 0..max_events {
            let Some(event) = self.pop_ready_event() else {
                break;
            };
            events.push(event);
        }
        events
    }

    /// Retry a callback returned intact by a dispatch backpressure error.
    pub fn retry_callback(
        &mut self,
        callback: DecodedClientCallback,
    ) -> Result<CallbackDispatchResult, CallbackDispatchError> {
        self.connected
            .as_mut()
            .expect("runtime owns connected session")
            .callback_transport
            .retry_callback(callback)
    }

    /// Update lifecycle state after an ordinary RPC call returns an error.
    /// RpcCallHandle intentionally keeps the response visible to the caller;
    /// the app reports its failure here so reconnect/terminal state is explicit.
    pub fn report_rpc_failure(&mut self, error: &RpcError) -> RuntimeRpcFailureClass {
        let class = classify_rpc_failure(error);
        self.apply_rpc_failure_state(error);
        class
    }

    /// Queue an ordinary MageServer invocation on the session's serialized RPC worker.
    /// Only one additional request may wait behind the currently executing RPC.
    pub fn call(
        &self,
        method: impl Into<String>,
        arguments: Vec<RpcArgument>,
    ) -> Result<RpcCallHandle, SessionRuntimeError> {
        self.ensure_active()?;
        let (reply, receiver) = mpsc::channel();
        self.try_send(RpcCommand::Call {
            method: method.into(),
            arguments,
            reply,
        })?;
        Ok(RpcCallHandle {
            receiver,
            completed: false,
        })
    }

    /// Queue XMage's typed Boolean prompt-response method.
    ///
    /// This invokes MageServer.sendPlayerBoolean(UUID, String, Boolean).
    /// game_id and player_session_id are supplied by the active prompt/session;
    /// the method does not infer either from callback payloads.
    pub fn send_player_boolean(
        &self,
        game_id: u128,
        player_session_id: impl Into<String>,
        value: bool,
    ) -> Result<RpcCallHandle, SessionRuntimeError> {
        self.call(
            "sendPlayerBoolean",
            vec![
                RpcArgument::Uuid(game_id),
                RpcArgument::String(player_session_id.into()),
                RpcArgument::Boolean(value),
            ],
        )
    }

    /// Queue XMage's typed Integer prompt-response method.
    ///
    /// This invokes MageServer.sendPlayerInteger(UUID, String, Integer).
    pub fn send_player_integer(
        &self,
        game_id: u128,
        player_session_id: impl Into<String>,
        value: i32,
    ) -> Result<RpcCallHandle, SessionRuntimeError> {
        self.call(
            "sendPlayerInteger",
            vec![
                RpcArgument::Uuid(game_id),
                RpcArgument::String(player_session_id.into()),
                RpcArgument::Integer(value),
            ],
        )
    }

    /// Queue XMage's typed String prompt-response method.
    ///
    /// This invokes MageServer.sendPlayerString(UUID, String, String).
    pub fn send_player_string(
        &self,
        game_id: u128,
        player_session_id: impl Into<String>,
        value: impl Into<String>,
    ) -> Result<RpcCallHandle, SessionRuntimeError> {
        self.call(
            "sendPlayerString",
            vec![
                RpcArgument::Uuid(game_id),
                RpcArgument::String(player_session_id.into()),
                RpcArgument::String(value.into()),
            ],
        )
    }

    /// Queue XMage's typed UUID prompt-response method.
    ///
    /// This invokes MageServer.sendPlayerUUID(UUID, String, UUID). UUID values
    /// use the same canonical 128-bit representation as the wire builder.
    pub fn send_player_uuid(
        &self,
        game_id: u128,
        player_session_id: impl Into<String>,
        value: u128,
    ) -> Result<RpcCallHandle, SessionRuntimeError> {
        self.call(
            "sendPlayerUUID",
            vec![
                RpcArgument::Uuid(game_id),
                RpcArgument::String(player_session_id.into()),
                RpcArgument::Uuid(value),
            ],
        )
    }

    /// Queue MageServer.sendPlayerManaType(UUID, UUID, String, ManaType).
    ///
    /// Both UUID arguments are preserved in their schema-defined order. The
    /// session ID and closed ManaType enum are supplied by the active prompt.
    pub fn send_player_mana_type(
        &self,
        first_uuid: u128,
        second_uuid: u128,
        player_session_id: impl Into<String>,
        mana_type: ManaType,
    ) -> Result<RpcCallHandle, SessionRuntimeError> {
        self.call(
            "sendPlayerManaType",
            vec![
                RpcArgument::Uuid(first_uuid),
                RpcArgument::Uuid(second_uuid),
                RpcArgument::String(player_session_id.into()),
                RpcArgument::Enum {
                    class_name: "mage.constants.ManaType".to_owned(),
                    constant: mana_type.java_constant().to_owned(),
                },
            ],
        )
    }

    /// Queue an invocation whose builder already contains complex DTO nodes.
    pub fn call_with_builder(
        &self,
        builder: InvocationBuilder,
        method: impl Into<String>,
        arguments: Vec<RpcArgument>,
    ) -> Result<RpcCallHandle, SessionRuntimeError> {
        self.ensure_active()?;
        let (reply, receiver) = mpsc::channel();
        self.try_send(RpcCommand::CallWithBuilder {
            builder,
            method: method.into(),
            arguments,
            reply,
        })?;
        Ok(RpcCallHandle {
            receiver,
            completed: false,
        })
    }

    /// Poll both callback sockets, advance expired ordering gaps, and enqueue a
    /// lease renewal when due. The primary RPC itself runs on the worker thread,
    /// so a slow renewal does not stop callback polling on this thread.
    pub fn poll(&mut self) -> Result<SessionRuntimePoll, SessionRuntimeError> {
        let now = Instant::now();
        let unix_ms = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis();
        self.poll_at(now, unix_ms)
    }

    /// Deterministic-clock variant for event loops and tests.
    pub fn poll_at(
        &mut self,
        now: Instant,
        unix_timestamp_ms: u128,
    ) -> Result<SessionRuntimePoll, SessionRuntimeError> {
        self.ensure_active()?;

        let mut result = SessionRuntimePoll {
            lease_renewal: self.complete_renewal_if_ready(now)?,
            lifecycle: self.lifecycle,
            ..SessionRuntimePoll::default()
        };
        if self.lifecycle != SessionRuntimeLifecycle::Active {
            result.lifecycle = self.lifecycle;
            return Ok(result);
        }

        let callback_result = {
            let connected = self
                .connected
                .as_mut()
                .expect("runtime owns connected session");
            connected.callback_transport.poll_once()
        };
        match callback_result {
            Ok(callback_poll) => result.callback_transport = callback_poll,
            Err(error) => {
                if callback_error_needs_recovery(&error) {
                    self.enter_callback_recovery(now);
                } else if !callback_error_is_backpressure(&error) {
                    self.lifecycle = SessionRuntimeLifecycle::Failed;
                }
                // A dispatch backpressure error owns the complete callback and
                // returns it to the caller. The session stays active so the
                // application can drain or retry that callback before reading.
                return Err(SessionRuntimeError::CallbackTransport(error));
            }
        }

        result.skipped_gap = self.advance_gap_deadline(now, None)?;
        if result.lease_renewal.is_none() {
            result.lease_renewal = self.schedule_renewal(now, unix_timestamp_ms)?;
        }
        result.lifecycle = self.lifecycle;
        Ok(result)
    }

    /// Poll only the action-2 control channel and advance lease/gap timers.
    /// Use when no decoded callback is being held outside the dispatcher.
    pub fn poll_maintenance(&mut self) -> Result<SessionRuntimePoll, SessionRuntimeError> {
        let now = Instant::now();
        let unix_ms = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis();
        self.poll_maintenance_at(now, unix_ms)
    }

    /// Poll PING/CREATE_CALLBACK_SOCKET and lease maintenance while protecting
    /// a callback held outside the dispatcher after backpressure. The gap timer
    /// may advance only up to, never across, this retained callback's ID.
    pub fn poll_maintenance_with_retained_callback(
        &mut self,
        retained_message_id: i32,
    ) -> Result<SessionRuntimePoll, SessionRuntimeError> {
        let now = Instant::now();
        let unix_ms = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis();
        self.poll_maintenance_with_retained_callback_at(now, unix_ms, retained_message_id)
    }

    /// Deterministic-clock variant of retained-callback maintenance.
    pub fn poll_maintenance_with_retained_callback_at(
        &mut self,
        now: Instant,
        unix_timestamp_ms: u128,
        retained_message_id: i32,
    ) -> Result<SessionRuntimePoll, SessionRuntimeError> {
        self.poll_maintenance_at_with_gap_policy(
            now,
            unix_timestamp_ms,
            Some(retained_message_id),
        )
    }

    /// Deterministic-clock variant of poll_maintenance.
    pub fn poll_maintenance_at(
        &mut self,
        now: Instant,
        unix_timestamp_ms: u128,
    ) -> Result<SessionRuntimePoll, SessionRuntimeError> {
        self.poll_maintenance_at_with_gap_policy(now, unix_timestamp_ms, None)
    }

    fn poll_maintenance_at_with_gap_policy(
        &mut self,
        now: Instant,
        unix_timestamp_ms: u128,
        protected_callback_id: Option<i32>,
    ) -> Result<SessionRuntimePoll, SessionRuntimeError> {
        self.ensure_active()?;
        let mut result = SessionRuntimePoll {
            lease_renewal: self.complete_renewal_if_ready(now)?,
            lifecycle: self.lifecycle,
            ..SessionRuntimePoll::default()
        };
        if self.lifecycle != SessionRuntimeLifecycle::Active {
            return Ok(result);
        }

        let command = self
            .connected
            .as_mut()
            .expect("runtime owns connected session")
            .callback_transport
            .try_receive_control_command();
        match command {
            Ok(control_command) => {
                result.callback_transport.control_command = control_command;
            }
            Err(error) => {
                if callback_error_needs_recovery(&error) {
                    self.enter_callback_recovery(now);
                } else {
                    self.lifecycle = SessionRuntimeLifecycle::Failed;
                }
                return Err(SessionRuntimeError::CallbackTransport(error));
            }
        }

        result.skipped_gap = self.advance_gap_deadline(now, protected_callback_id)?;
        if result.lease_renewal.is_none() {
            result.lease_renewal = self.schedule_renewal(now, unix_timestamp_ms)?;
        }
        result.lifecycle = self.lifecycle;
        Ok(result)
    }

    /// Earliest timer deadline the app should include in its event loop.
    /// Returns None while the lease RPC is in flight or the runtime is inactive.
    pub fn next_deadline(&self) -> Option<Instant> {
        let lease_deadline = if self.renewal_in_flight.is_none() {
            Some(self.lease_schedule.deadline())
        } else {
            None
        };

        if self.lifecycle == SessionRuntimeLifecycle::CallbackNeedsRecovery {
            return match (lease_deadline, self.callback_recovery_retry_at) {
                (Some(lease), Some(recovery)) => Some(lease.min(recovery)),
                (Some(deadline), None) | (None, Some(deadline)) => Some(deadline),
                (None, None) => None,
            };
        }
        if self.lifecycle != SessionRuntimeLifecycle::Active {
            return None;
        }

        match (lease_deadline, self.gap_deadline) {
            (Some(lease), Some(gap)) => Some(lease.min(gap)),
            (Some(deadline), None) | (None, Some(deadline)) => Some(deadline),
            (None, None) => None,
        }
    }

    /// Retry callback-channel recovery when its bounded backoff deadline is due.
    /// The dispatcher and its queued callbacks/message cursor are retained.
    /// The action-2 reconnect handshake is synchronous; the action-4 stream-open
    /// RPC is queued and completed asynchronously through subsequent polls.
    /// Call from a session-management task rather than a UI thread.
    pub fn recover_callback_transport_at(
        &mut self,
        now: Instant,
    ) -> Result<CallbackRecoveryEvent, SessionRuntimeError> {
        let unix_timestamp_ms = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis();
        self.recover_callback_transport_at_with_time(now, unix_timestamp_ms)
    }

    /// Deterministic-clock variant that also services the primary callback
    /// lease while the action-2/action-4 callback channel is being recovered.
    pub fn recover_callback_transport_at_with_time(
        &mut self,
        now: Instant,
        unix_timestamp_ms: u128,
    ) -> Result<CallbackRecoveryEvent, SessionRuntimeError> {
        if self.lifecycle != SessionRuntimeLifecycle::CallbackNeedsRecovery {
            return Err(SessionRuntimeError::InvalidLifecycle(self.lifecycle));
        }

        // The callback transport may be unavailable for several seconds, but
        // its lease is maintained independently over the primary RPC channel.
        // Renewal and callback stream-open commands share the ordered control
        // queue, so an already-queued renewal remains ahead of the stream-open.
        if let Some(event) = self.complete_renewal_if_ready(now)? {
            match event {
                LeaseRenewalEvent::ReconnectRequired { error } => {
                    return Ok(CallbackRecoveryEvent::ReconnectRequired { error });
                }
                LeaseRenewalEvent::TerminalFailure { error } => {
                    return Ok(CallbackRecoveryEvent::TerminalFailure { error });
                }
                LeaseRenewalEvent::RetriesExhausted { attempts, error } => {
                    return Ok(CallbackRecoveryEvent::RetriesExhausted { attempts, error });
                }
                LeaseRenewalEvent::Started
                | LeaseRenewalEvent::Succeeded
                | LeaseRenewalEvent::RetryScheduled { .. } => {}
            }
        }
        self.schedule_renewal(now, unix_timestamp_ms)?;

        // Never wait for the primary RPC worker on the callback polling thread.
        // The worker owns the primary socket; poll its reply channel on the next
        // event-loop iteration instead.
        if self.callback_stream_open_in_flight.is_some() {
            // OpenCallbackStream causes JBoss to request a replacement action-4
            // socket over the action-2 control channel. Keep servicing that
            // command while the primary RPC reply is pending; otherwise waiting
            // for the reply before polling action-2 can deadlock the handshake.
            if let Err(error) = self.poll_callback_recovery_control() {
                return self.handle_callback_recovery_error(now, error);
            }
            return match self.complete_callback_stream_open() {
                Ok(Some(())) => {
                    self.finish_callback_recovery();
                    Ok(CallbackRecoveryEvent::Recovered)
                }
                Ok(None) => Ok(CallbackRecoveryEvent::InProgress),
                Err(error) => self.handle_callback_recovery_error(now, error),
            };
        }

        let retry_at = self.callback_recovery_retry_at.unwrap_or(now);
        if now < retry_at {
            return Ok(CallbackRecoveryEvent::NotDue { retry_at });
        }

        match self.recover_callback_transport_once() {
            Ok(()) => Ok(CallbackRecoveryEvent::InProgress),
            Err(error) => self.handle_callback_recovery_error(now, error),
        }
    }

    fn finish_callback_recovery(&mut self) {
        self.lifecycle = SessionRuntimeLifecycle::Active;
        self.callback_recovery_attempts = 0;
        self.callback_recovery_retry_at = None;
        self.gap_deadline_expected = None;
        self.gap_deadline = None;
    }

    fn handle_callback_recovery_error(
        &mut self,
        now: Instant,
        error: SessionRuntimeError,
    ) -> Result<CallbackRecoveryEvent, SessionRuntimeError> {
        let message = error.to_string();
        let failure_class = classify_callback_recovery_failure(&error, self.lifecycle);
        match failure_class {
            CallbackRecoveryFailureClass::Transient => {
                self.callback_recovery_attempts =
                    self.callback_recovery_attempts.saturating_add(1);
                if self.callback_recovery_attempts > self.config.max_callback_recovery_retries {
                    self.lifecycle = SessionRuntimeLifecycle::Failed;
                    self.callback_recovery_retry_at = None;
                    Ok(CallbackRecoveryEvent::RetriesExhausted {
                        attempts: self.callback_recovery_attempts.saturating_sub(1),
                        error: message,
                    })
                } else {
                    let attempt = self.callback_recovery_attempts;
                    let delay = self.config.callback_recovery_retry_delay(attempt);
                    let retry_at = self.schedule_callback_recovery_retry(now, delay)?;
                    Ok(CallbackRecoveryEvent::RetryScheduled {
                        attempt,
                        retry_at,
                        error: message,
                    })
                }
            }
            CallbackRecoveryFailureClass::ReconnectRequired => {
                self.lifecycle = SessionRuntimeLifecycle::ReconnectRequired;
                self.callback_recovery_retry_at = None;
                Ok(CallbackRecoveryEvent::ReconnectRequired { error: message })
            }
            CallbackRecoveryFailureClass::Terminal => {
                self.lifecycle = SessionRuntimeLifecycle::Failed;
                self.callback_recovery_retry_at = None;
                Ok(CallbackRecoveryEvent::TerminalFailure { error: message })
            }
        }
    }

    fn poll_callback_recovery_control(&mut self) -> Result<(), SessionRuntimeError> {
        let result = self
            .connected
            .as_mut()
            .expect("runtime owns connected session")
            .callback_transport
            .try_receive_control_command();
        match result {
            Ok(_) => Ok(()),
            // A transient action-2 loss while stream-open is pending is resolved
            // by the in-flight RPC result and the next bounded recovery attempt.
            // Keep polling the RPC reply rather than replacing the socket twice.
            Err(error) if callback_error_needs_recovery(&error) => Ok(()),
            Err(error) => Err(SessionRuntimeError::CallbackTransport(error)),
        }
    }

    fn complete_callback_stream_open(
        &mut self,
    ) -> Result<Option<()>, SessionRuntimeError> {
        let completion = self
            .callback_stream_open_in_flight
            .as_ref()
            .ok_or_else(|| {
                SessionRuntimeError::CallbackRecoveryStopped(
                    "callback stream-open reply is not pending".to_owned(),
                )
            })?
            .try_recv();

        let completion = match completion {
            Ok(result) => result,
            Err(TryRecvError::Empty) => return Ok(None),
            Err(TryRecvError::Disconnected) => {
                self.callback_stream_open_in_flight = None;
                self.mark_rpc_worker_stopped();
                return Err(SessionRuntimeError::RpcWorkerStopped);
            }
        };
        self.callback_stream_open_in_flight = None;

        match completion {
            Ok(response) => {
                self.connected
                    .as_mut()
                    .expect("runtime owns connected session")
                    .callback_registration
                    .stream_open_response = response;
                Ok(Some(()))
            }
            Err(error) => {
                self.apply_rpc_failure_state(&error);
                if error.has_ambiguous_primary_exchange() {
                    if let Some(connected) = self.connected.as_mut() {
                        connected.callback_transport.shutdown();
                    }
                }
                Err(SessionRuntimeError::Rpc(error))
            }
        }
    }

    fn schedule_callback_recovery_retry(
        &mut self,
        now: Instant,
        delay: Duration,
    ) -> Result<Instant, SessionRuntimeError> {
        match now.checked_add(delay) {
            Some(retry_at) => {
                self.callback_recovery_retry_at = Some(retry_at);
                Ok(retry_at)
            }
            None => {
                self.lifecycle = SessionRuntimeLifecycle::Failed;
                self.callback_recovery_retry_at = None;
                Err(LeaseScheduleError {
                    requested_delay: delay,
                }
                .into())
            }
        }
    }

    /// Current callback recovery deadline, if callback-channel recovery is pending.
    pub fn callback_recovery_deadline(&self) -> Option<Instant> {
        if self.lifecycle == SessionRuntimeLifecycle::CallbackNeedsRecovery {
            self.callback_recovery_retry_at
        } else {
            None
        }
    }

    /// Compatibility wrapper for callers that expect a synchronous Result.
    /// Prefer recover_callback_transport_at to distinguish scheduled retries
    /// from terminal and primary-reconnect outcomes.
    pub fn recover_callback_transport(&mut self) -> Result<(), SessionRuntimeError> {
        let now = Instant::now();
        match self.recover_callback_transport_at(now)? {
            CallbackRecoveryEvent::Recovered => Ok(()),
            CallbackRecoveryEvent::InProgress => Err(SessionRuntimeError::CallbackRecoveryPending {
                retry_at: now,
                message: "callback stream-open RPC is still in progress".to_owned(),
            }),
            CallbackRecoveryEvent::NotDue { retry_at } => {
                Err(SessionRuntimeError::CallbackRecoveryPending {
                    retry_at,
                    message: "backoff deadline has not elapsed".to_owned(),
                })
            }
            CallbackRecoveryEvent::RetryScheduled {
                retry_at, error, ..
            } => Err(SessionRuntimeError::CallbackRecoveryPending {
                retry_at,
                message: error,
            }),
            CallbackRecoveryEvent::ReconnectRequired { error }
            | CallbackRecoveryEvent::TerminalFailure { error }
            | CallbackRecoveryEvent::RetriesExhausted { error, .. } => {
                Err(SessionRuntimeError::CallbackRecoveryStopped(error))
            }
        }
    }

    fn enter_callback_recovery(&mut self, now: Instant) {
        if self.lifecycle != SessionRuntimeLifecycle::CallbackNeedsRecovery {
            self.callback_recovery_attempts = 0;
            self.callback_recovery_retry_at = Some(now);
        }
        self.lifecycle = SessionRuntimeLifecycle::CallbackNeedsRecovery;
    }

    fn recover_callback_transport_once(&mut self) -> Result<(), SessionRuntimeError> {
        if self.callback_stream_open_in_flight.is_some() {
            return Ok(());
        }

        let callback_session_id = {
            let connected = self
                .connected
                .as_mut()
                .expect("runtime owns connected session");
            if !connected.callback_transport.listener_registered() {
                return Err(SessionRuntimeError::CallbackRecoveryStopped(
                    "callback listener is no longer registered; a fresh authenticated session is required"
                        .to_owned(),
                ));
            }

            // Reattach the action-2 control socket to the existing listener.
            // Do not call removeListener/addListener: that pair destroys the
            // server-side authenticated player SessionManager entry.
            connected.callback_transport.reconnect_control()?;
            connected.callback_transport.callback_session_id().to_owned()
        };

        // Queue the action-4 stream-open on the serialized primary RPC worker.
        // Its reply is retained and polled by recover_callback_transport_at;
        // the user-initiated callback reader never blocks on the default-QoS worker.
        self.request_open_callback_stream(callback_session_id)?;
        self.callback_recovery_retry_at = None;
        Ok(())
    }

    /// Orderly shutdown. This waits for any in-flight renewal, removes the
    /// listener, closes local callback sockets, releases the ClientHolder and
    /// lease, and finally closes the primary RPC connection.
    pub fn shutdown(self) -> Result<(), SessionRuntimeShutdownError> {
        self.shutdown_with_keep_games_active(false)
    }

    /// Detach the callback listener while marking the user session to keep
    /// tables and games active until the server inactivity timeout.
    pub fn shutdown_keep_games_active(self) -> Result<(), SessionRuntimeShutdownError> {
        self.shutdown_with_keep_games_active(true)
    }

    fn shutdown_with_keep_games_active(
        mut self,
        keep_games_active: bool,
    ) -> Result<(), SessionRuntimeShutdownError> {
        self.lifecycle = SessionRuntimeLifecycle::ShuttingDown;
        let mut issues = Vec::new();
        let mut primary_rpc_usable = self.primary_rpc_usable;

        if let Some(receiver) = self.renewal_in_flight.take() {
            match receiver.recv() {
                Ok(Ok(_completed_at)) => {}
                Ok(Err(error)) => {
                    if error.has_ambiguous_primary_exchange() {
                        primary_rpc_usable = false;
                    }
                    issues.push(SessionRuntimeShutdownIssue {
                        operation: "finish in-flight lease renewal",
                        message: error.to_string(),
                    });
                }
                Err(_) => {
                    primary_rpc_usable = false;
                    issues.push(SessionRuntimeShutdownIssue {
                        operation: "finish in-flight lease renewal",
                        message: "RPC worker stopped before returning a result".to_owned(),
                    });
                }
            }
        }
        primary_rpc_usable &= !self
            .rpc_worker
            .as_ref()
            .is_some_and(JoinHandle::is_finished);

        if primary_rpc_usable {
            // The worker gives control commands priority. Place a barrier in the
            // application FIFO before cleanup so every previously accepted side
            // effect completes before listener removal, lease disconnect, and close.
            if let Err(message) = self.wait_application_barrier() {
                primary_rpc_usable = false;
                issues.push(SessionRuntimeShutdownIssue {
                    operation: "drain queued application RPCs",
                    message,
                });
            }
        }
        if !primary_rpc_usable {
            issues.push(SessionRuntimeShutdownIssue {
                operation: "primary RPC cleanup",
                message: "skipped because the primary response stream is unavailable or ambiguous; the server listener and lease will expire normally".to_owned(),
            });
        }

        let listener_to_remove = if primary_rpc_usable {
            self.connected.as_ref().and_then(|connected| {
                connected.callback_transport.listener_registered().then(|| {
                    (
                        connected.callback_transport.listener_id().to_owned(),
                        shutdown_callback_session_id(
                            connected.callback_transport.callback_session_id(),
                            keep_games_active,
                        )
                        .to_owned(),
                    )
                })
            })
        } else {
            None
        };
        let listener_was_registered = listener_to_remove.is_some();
        let listener_removed = if !primary_rpc_usable {
            false
        } else if let Some((listener_id, callback_session_id)) = listener_to_remove {
            let result = self.wait_response_command(|reply| RpcCommand::RemoveListener {
                listener_id,
                callback_session_id,
                reply,
            });
            if let Some(connected) = self.connected.as_mut() {
                connected.callback_transport.set_listener_registered(false);
            }

            match result {
                Ok(response) => {
                    if response.is_exception() {
                        issues.push(SessionRuntimeShutdownIssue {
                            operation: "removeListener",
                            message: response
                                .exception_summary()
                                .unwrap_or_else(|| "server returned an unspecified exception".to_owned()),
                        });
                    }
                    true
                }
                Err(message) => {
                    primary_rpc_usable = false;
                    issues.push(SessionRuntimeShutdownIssue {
                        operation: "removeListener",
                        message,
                    });
                    false
                }
            }
        } else {
            true
        };
        if let Some(connected) = self.connected.as_mut() {
            connected.callback_transport.shutdown();
        }

        if listener_removed {
            let lease = self.lease.clone();
            if let Err(message) =
                self.wait_unit_command(|reply| RpcCommand::DisconnectLease { lease, reply })
            {
                issues.push(SessionRuntimeShutdownIssue {
                    operation: "disconnect callback lease",
                    message,
                });
            }
        } else if primary_rpc_usable {
            issues.push(SessionRuntimeShutdownIssue {
                operation: "disconnect callback lease",
                message: "skipped because removeListener response was ambiguous; the server lease will expire normally".to_owned(),
            });
        } else if listener_was_registered {
            issues.push(SessionRuntimeShutdownIssue {
                operation: "disconnect callback lease",
                message: "skipped because listener removal was not confirmed; the server lease will expire normally".to_owned(),
            });
        }

        if primary_rpc_usable {
            if let Err(message) = self.wait_unit_command(|reply| RpcCommand::Close { reply }) {
                issues.push(SessionRuntimeShutdownIssue {
                    operation: "close primary RPC connection",
                    message,
                });
            }
        }

        if let Some(worker) = self.rpc_worker.take() {
            if worker.join().is_err() {
                issues.push(SessionRuntimeShutdownIssue {
                    operation: "join RPC worker",
                    message: "RPC worker panicked".to_owned(),
                });
            }
        }

        self.lifecycle = SessionRuntimeLifecycle::Closed;
        if issues.is_empty() {
            Ok(())
        } else {
            Err(SessionRuntimeShutdownError { issues })
        }
    }

    fn apply_rpc_failure_state(&mut self, error: &RpcError) {
        if error.has_ambiguous_primary_exchange() {
            self.primary_rpc_usable = false;
        }
        match classify_rpc_failure(error) {
            RuntimeRpcFailureClass::Transient => {}
            RuntimeRpcFailureClass::ReconnectRequired => {
                self.lifecycle = SessionRuntimeLifecycle::ReconnectRequired;
            }
            RuntimeRpcFailureClass::Terminal => {
                self.lifecycle = SessionRuntimeLifecycle::Failed;
            }
        }
    }

    fn ensure_active(&self) -> Result<(), SessionRuntimeError> {
        if self.lifecycle == SessionRuntimeLifecycle::Active {
            Ok(())
        } else {
            Err(SessionRuntimeError::InvalidLifecycle(self.lifecycle))
        }
    }

    fn try_send(&self, command: RpcCommand) -> Result<(), SessionRuntimeError> {
        match self.rpc_commands.try_send(command) {
            Ok(()) => Ok(()),
            Err(TrySendError::Full(_)) => Err(SessionRuntimeError::RpcQueueFull),
            Err(TrySendError::Disconnected(_)) => Err(SessionRuntimeError::RpcWorkerStopped),
        }
    }

    fn schedule_renewal(
        &mut self,
        now: Instant,
        unix_timestamp_ms: u128,
    ) -> Result<Option<LeaseRenewalEvent>, SessionRuntimeError> {
        if self.renewal_in_flight.is_some() || !self.lease_schedule.is_due(now) {
            return Ok(None);
        }

        let (reply, receiver) = mpsc::channel();
        let command = RpcCommand::RenewLease {
            lease: self.lease.clone(),
            timestamp_ms: unix_timestamp_ms,
            reply,
        };
        match self.rpc_control_commands.try_send(command) {
            Ok(()) => {
                self.renewal_in_flight = Some(receiver);
                Ok(Some(LeaseRenewalEvent::Started))
            }
            Err(TrySendError::Full(_)) => {
                // An application RPC is already queued or being written. Keep
                // callback polling active and retry shortly instead of queueing
                // an unbounded backlog ahead of lease traffic.
                if let Err(error) = self.lease_schedule.defer_retry(now, RPC_QUEUE_BUSY_RETRY) {
                    self.lifecycle = SessionRuntimeLifecycle::Failed;
                    return Err(error.into());
                }
                Ok(None)
            }
            Err(TrySendError::Disconnected(_)) => {
                self.lifecycle = SessionRuntimeLifecycle::Failed;
                Err(SessionRuntimeError::RpcWorkerStopped)
            }
        }
    }

    fn complete_renewal_if_ready(
        &mut self,
        now: Instant,
    ) -> Result<Option<LeaseRenewalEvent>, SessionRuntimeError> {
        let completion = match self.renewal_in_flight.as_ref() {
            None => return Ok(None),
            Some(receiver) => match receiver.try_recv() {
                Ok(result) => Some(result),
                Err(TryRecvError::Empty) => None,
                Err(TryRecvError::Disconnected) => {
                    self.renewal_in_flight = None;
                    self.lifecycle = SessionRuntimeLifecycle::Failed;
                    return Err(SessionRuntimeError::RpcWorkerStopped);
                }
            },
        };
        let Some(completion) = completion else {
            return Ok(None);
        };

        self.renewal_in_flight = None;
        match completion {
            Ok(completed_at) => {
                if let Err(error) = self.lease_schedule.mark_renewed(completed_at) {
                    self.lifecycle = SessionRuntimeLifecycle::Failed;
                    return Err(error.into());
                }
                self.renewal_attempts = 0;
                Ok(Some(LeaseRenewalEvent::Succeeded))
            }
            Err(error) => Ok(Some(self.handle_renewal_error(now, error))),
        }
    }

    fn handle_renewal_error(&mut self, now: Instant, error: RpcError) -> LeaseRenewalEvent {
        if error.has_ambiguous_primary_exchange() {
            self.primary_rpc_usable = false;
        }
        let message = error.to_string();
        match classify_rpc_failure(&error) {
            RuntimeRpcFailureClass::Transient => {
                self.renewal_attempts = self.renewal_attempts.saturating_add(1);
                if self.renewal_attempts > self.config.max_lease_retry_attempts {
                    self.lifecycle = SessionRuntimeLifecycle::Failed;
                    LeaseRenewalEvent::RetriesExhausted {
                        attempts: self.renewal_attempts.saturating_sub(1),
                        error: message,
                    }
                } else {
                    let delay = self.config.retry_delay(self.renewal_attempts);
                    if let Err(schedule_error) = self.lease_schedule.defer_retry(now, delay) {
                        self.lifecycle = SessionRuntimeLifecycle::Failed;
                        return LeaseRenewalEvent::TerminalFailure {
                            error: format!("{message}; retry deadline could not be represented: {schedule_error}"),
                        };
                    }
                    LeaseRenewalEvent::RetryScheduled {
                        attempt: self.renewal_attempts,
                        retry_at: self.lease_schedule.deadline(),
                        error: message,
                    }
                }
            }
            RuntimeRpcFailureClass::ReconnectRequired => {
                self.lifecycle = SessionRuntimeLifecycle::ReconnectRequired;
                LeaseRenewalEvent::ReconnectRequired { error: message }
            }
            RuntimeRpcFailureClass::Terminal => {
                self.lifecycle = SessionRuntimeLifecycle::Failed;
                LeaseRenewalEvent::TerminalFailure { error: message }
            }
        }
    }

    fn advance_gap_deadline(
        &mut self,
        now: Instant,
        protected_callback_id: Option<i32>,
    ) -> Result<Option<CallbackGapResult>, SessionRuntimeError> {
        let pending = self.callback_transport().pending_len();
        let expected_message_id = self.callback_transport().expected_message_id();
        if let Err(error) = refresh_gap_deadline(
            pending,
            expected_message_id,
            self.config.callback_gap_timeout,
            now,
            &mut self.gap_deadline_expected,
            &mut self.gap_deadline,
        ) {
            self.lifecycle = SessionRuntimeLifecycle::Failed;
            self.gap_deadline = None;
            return Err(error.into());
        }

        if !self.gap_deadline.is_some_and(|deadline| now >= deadline) {
            return Ok(None);
        }

        let transport = &mut self
            .connected
            .as_mut()
            .expect("runtime owns connected session")
            .callback_transport;
        let skipped = match protected_callback_id {
            Some(message_id) => transport.skip_expired_gap_before(message_id),
            None => transport.skip_expired_gap(),
        }
        .map_err(SessionRuntimeError::Reorder)?;

        // A gap skip advances the ordering cursor. Any remaining pending
        // callbacks are now waiting behind a different expected ID and receive
        // a fresh timeout window.
        self.gap_deadline_expected = None;
        self.gap_deadline = None;
        let pending = self.callback_transport().pending_len();
        let expected_message_id = self.callback_transport().expected_message_id();
        if let Err(error) = refresh_gap_deadline(
            pending,
            expected_message_id,
            self.config.callback_gap_timeout,
            now,
            &mut self.gap_deadline_expected,
            &mut self.gap_deadline,
        ) {
            self.lifecycle = SessionRuntimeLifecycle::Failed;
            self.gap_deadline = None;
            return Err(error.into());
        }
        Ok(Some(skipped))
    }

    fn wait_application_barrier(&self) -> Result<(), String> {
        let (reply, receiver) = mpsc::channel();
        self.rpc_commands
            .send(RpcCommand::ApplicationBarrier { reply })
            .map_err(|_| "RPC worker stopped before accepting application barrier".to_owned())?;
        receiver
            .recv()
            .map_err(|_| "RPC worker stopped before draining queued application RPCs".to_owned())
    }

    fn request_open_callback_stream(
        &mut self,
        callback_session_id: String,
    ) -> Result<(), SessionRuntimeError> {
        let (reply, receiver) = mpsc::channel();
        match self.rpc_control_commands.try_send(RpcCommand::OpenCallbackStream {
            callback_session_id,
            reply,
        }) {
            Ok(()) => {
                self.callback_stream_open_in_flight = Some(receiver);
                Ok(())
            }
            Err(TrySendError::Full(_)) => Err(SessionRuntimeError::RpcQueueFull),
            Err(TrySendError::Disconnected(_)) => {
                self.mark_rpc_worker_stopped();
                Err(SessionRuntimeError::RpcWorkerStopped)
            }
        }
    }

    fn wait_response_command(
        &self,
        build: impl FnOnce(mpsc::Sender<Result<RpcResponse, RpcError>>) -> RpcCommand,
    ) -> Result<RpcResponse, String> {
        let (reply, receiver) = mpsc::channel();
        self.rpc_control_commands
            .send(build(reply))
            .map_err(|_| "RPC worker stopped before accepting cleanup request".to_owned())?;
        receiver
            .recv()
            .map_err(|_| "RPC worker stopped before returning cleanup result".to_owned())?
            .map_err(|error| error.to_string())
    }

    fn wait_unit_command(
        &self,
        build: impl FnOnce(mpsc::Sender<Result<(), RpcError>>) -> RpcCommand,
    ) -> Result<(), String> {
        let (reply, receiver) = mpsc::channel();
        self.rpc_control_commands
            .send(build(reply))
            .map_err(|_| "RPC worker stopped before accepting cleanup request".to_owned())?;
        receiver
            .recv()
            .map_err(|_| "RPC worker stopped before returning cleanup result".to_owned())?
            .map_err(|error| error.to_string())
    }

}

fn refresh_gap_deadline(
    pending_callbacks: usize,
    expected_message_id: i64,
    timeout: Duration,
    now: Instant,
    tracked_expected: &mut Option<i64>,
    deadline: &mut Option<Instant>,
) -> Result<(), LeaseScheduleError> {
    if pending_callbacks == 0 {
        *tracked_expected = None;
        *deadline = None;
    } else if *tracked_expected != Some(expected_message_id) || deadline.is_none() {
        let next_deadline = now.checked_add(timeout).ok_or(LeaseScheduleError {
            requested_delay: timeout,
        })?;
        *tracked_expected = Some(expected_message_id);
        *deadline = Some(next_deadline);
    }
    Ok(())
}

fn is_transient_callback_io(error: &io::Error) -> bool {
    matches!(
        error.kind(),
        io::ErrorKind::WouldBlock
            | io::ErrorKind::Interrupted
            | io::ErrorKind::TimedOut
            | io::ErrorKind::ConnectionRefused
            | io::ErrorKind::ConnectionReset
            | io::ErrorKind::ConnectionAborted
            | io::ErrorKind::BrokenPipe
            | io::ErrorKind::UnexpectedEof
            | io::ErrorKind::NotConnected
            | io::ErrorKind::AddrNotAvailable
            | io::ErrorKind::AddrInUse
    )
}

fn classify_callback_recovery_failure(
    error: &SessionRuntimeError,
    lifecycle: SessionRuntimeLifecycle,
) -> CallbackRecoveryFailureClass {
    match lifecycle {
        SessionRuntimeLifecycle::ReconnectRequired => {
            return CallbackRecoveryFailureClass::ReconnectRequired;
        }
        SessionRuntimeLifecycle::Failed => return CallbackRecoveryFailureClass::Terminal,
        _ => {}
    }

    match error {
        SessionRuntimeError::CallbackSocketRecovery(BisocketError::Io(error))
        | SessionRuntimeError::CallbackSocketRecovery(BisocketError::Connection(
            xmage_jboss_remoting::ConnectionError::Io(error),
        )) if is_transient_callback_io(error) => CallbackRecoveryFailureClass::Transient,
        SessionRuntimeError::CallbackSocketRecovery(BisocketError::Connection(
            xmage_jboss_remoting::ConnectionError::Closed,
        )) => CallbackRecoveryFailureClass::Transient,
        SessionRuntimeError::CallbackSocketRecovery(_) => CallbackRecoveryFailureClass::Terminal,
        SessionRuntimeError::Rpc(error) => match classify_rpc_failure(error) {
            RuntimeRpcFailureClass::Transient => CallbackRecoveryFailureClass::Transient,
            RuntimeRpcFailureClass::ReconnectRequired => {
                CallbackRecoveryFailureClass::ReconnectRequired
            }
            RuntimeRpcFailureClass::Terminal => CallbackRecoveryFailureClass::Terminal,
        },
        SessionRuntimeError::RpcQueueFull => CallbackRecoveryFailureClass::Transient,
        SessionRuntimeError::RpcWorkerStopped => CallbackRecoveryFailureClass::ReconnectRequired,
        SessionRuntimeError::CallbackTransport(error) if callback_error_needs_recovery(error) => {
            CallbackRecoveryFailureClass::Transient
        }
        _ => CallbackRecoveryFailureClass::Terminal,
    }
}

#[cfg(test)]
fn callback_registration_may_be_active(error: &SessionRuntimeError) -> bool {
    matches!(
        error,
        SessionRuntimeError::Rpc(
            RpcError::CallbackRegistrationCleanupFailed { .. }
                | RpcError::CallbackRegistrationIncomplete { .. }
        )
    )
}

fn callback_error_is_backpressure(error: &CallbackTransportError) -> bool {
    match error {
        CallbackTransportError::CallbackPoll(CallbackPollError::Dispatch(error)) => {
            error.kind.is_recoverable_backpressure()
        }
        _ => false,
    }
}

fn callback_error_needs_recovery(error: &CallbackTransportError) -> bool {
    match error {
        CallbackTransportError::Bisocket(BisocketError::Io(_))
        | CallbackTransportError::Bisocket(BisocketError::Connection(_)) => true,
        CallbackTransportError::CallbackPoll(CallbackPollError::Receive(
            CallbackReceiveError::Socket(_) | CallbackReceiveError::Closed,
        )) => true,
        CallbackTransportError::CallbackSocketNotReady
        | CallbackTransportError::Bisocket(
            BisocketError::InvalidListenerIdLength(_) | BisocketError::UnexpectedCommand(_),
        )
        | CallbackTransportError::CallbackPoll(
            CallbackPollError::Receive(
                CallbackReceiveError::Decode(_) | CallbackReceiveError::Wire(_),
            )
            | CallbackPollError::Dispatch(_),
        ) => false,
    }
}

/// A cleanup failure does not prevent later cleanup stages from being attempted.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct SessionRuntimeShutdownIssue {
    pub operation: &'static str,
    pub message: String,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct SessionRuntimeShutdownError {
    pub issues: Vec<SessionRuntimeShutdownIssue>,
}

impl std::fmt::Display for SessionRuntimeShutdownError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            formatter,
            "session shutdown had {} failure(s)",
            self.issues.len()
        )?;
        for issue in &self.issues {
            write!(formatter, "; {}: {}", issue.operation, issue.message)?;
        }
        Ok(())
    }
}

impl std::error::Error for SessionRuntimeShutdownError {}

impl Drop for SessionRuntime {
    fn drop(&mut self) {
        if let Some(connected) = self.connected.as_mut() {
            connected.callback_transport.shutdown();
        }
        // Dropping rpc_commands closes the worker's receive loop after any
        // currently-running call. No blocking join is performed from Drop.
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use bytes::Bytes;
    use crate::callback_transport::{CallbackTransport, CallbackTransportConfig};
    use crate::session::{ClientMageVersion, ServerStateView, UserLoginResult};
    use std::io::Read;
    use std::net::{TcpListener, TcpStream};
    use std::thread;
    use xmage_java_ser::ObjectGraph;
    use xmage_jboss_remoting::ConnectionError;

    use crate::callback::CallbackEnvelope;
    use crate::callback_dispatch::CallbackDispatchErrorKind;

    fn test_callback(message_id: i32) -> DecodedClientCallback {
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

    fn read_rpc_method_and_first_string(
        connection: &mut xmage_jboss_remoting::RemotingConnection,
    ) -> String {
        let record = connection.receive_record().unwrap();
        let xmage_jboss_remoting::RemotingRecord::Message {
            payload, decoded, ..
        } = record
        else {
            panic!("expected an RPC request");
        };
        let request =
            xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
        assert_eq!(request.session_id.as_deref(), Some("worker-session"));
        let invocation = xmage_jboss_remoting::decode_name_based_invocation(
            &decoded.graph,
            request.argument.unwrap(),
        )
        .unwrap();
        assert_eq!(invocation.method_name, "ping");
        let first = invocation.parameters[0].expect("ping request should include a first argument");
        match decoded.graph.node(first) {
            Some(xmage_java_ser::ValueNode::String(value)) => value.try_to_string().unwrap(),
            other => panic!("expected first string parameter, got {other:?}"),
        }
    }

    fn send_rpc_ack(connection: &mut xmage_jboss_remoting::RemotingConnection) {
        let mut builder = InvocationBuilder::new();
        let ack = builder.add_string("ack").unwrap();
        let response = builder
            .build_response(Some("worker-session"), false, Some(ack), None)
            .unwrap();
        response.send(connection).unwrap();
    }

    #[test]
    fn shutdown_skips_lease_disconnect_when_remove_listener_response_is_ambiguous() {
        fn empty_response(session_id: &str) -> RpcResponse {
            let builder = InvocationBuilder::new();
            let message = builder
                .build_response(Some(session_id), false, None, None)
                .unwrap();
            let envelope = xmage_jboss_remoting::decode_invocation_response(
                &message.graph,
                message.root,
            )
            .unwrap();
            RpcResponse {
                graph: message.graph,
                envelope,
            }
        }

        fn read_action(stream: &mut TcpStream) -> (u8, String) {
            let mut header = [0u8; 3];
            stream.read_exact(&mut header).unwrap();
            let length = u16::from_be_bytes([header[1], header[2]]) as usize;
            let mut listener_id = vec![0u8; length];
            stream.read_exact(&mut listener_id).unwrap();
            (header[0], String::from_utf8(listener_id).unwrap())
        }

        let primary_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let primary_address = primary_listener.local_addr().unwrap();
        let primary_server = thread::spawn(move || {
            let (stream, _) = primary_listener.accept().unwrap();
            let mut connection = xmage_jboss_remoting::RemotingConnection::handshake(
                stream,
                Duration::from_secs(2),
                xmage_java_ser::DecodeLimits::default(),
            )
            .unwrap();

            assert!(matches!(
                connection.receive_record().unwrap(),
                xmage_jboss_remoting::RemotingRecord::Message { .. }
            ));
            assert!(
                matches!(
                    connection.receive_record(),
                    Err(xmage_jboss_remoting::ConnectionError::Closed)
                ),
                "no follow-up lease-disconnect RPC may be sent after an ambiguous removeListener response"
            );
        });

        let callback_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let callback_address = callback_listener.local_addr().unwrap();
        let callback_server = thread::spawn(move || {
            let (mut control, _) = callback_listener.accept().unwrap();
            control
                .set_read_timeout(Some(Duration::from_secs(2)))
                .unwrap();
            assert_eq!(read_action(&mut control), (2, "runtime-listener".into()));
            let mut byte = [0u8; 1];
            assert_eq!(control.read(&mut byte).unwrap(), 0);
        });

        let mut callback_transport = CallbackTransport::connect(
            CallbackTransportConfig::new(
                callback_address,
                "runtime-listener",
                "127.0.0.1",
                45678,
                "runtime-session",
            )
            .with_timeouts(Duration::from_secs(2), Duration::from_secs(2)),
        )
        .unwrap();
        callback_transport.set_listener_registered(true);

        let response = empty_response("runtime-session");
        let connected = ConnectedUserSession {
            callback_transport,
            callback_registration: CallbackTransportRegistration {
                add_listener_response: empty_response("runtime-session"),
                stream_open_response: empty_response("runtime-session"),
            },
            login: UserLoginResult {
                connect_user_response: empty_response("runtime-session"),
                server_state_response: empty_response("runtime-session"),
                server_state: ServerStateView {
                    cards_content_version: 0,
                    expansions_content_version: 0,
                    test_mode: false,
                    deck_types: Vec::new(),
                    draft_cubes: Vec::new(),
                    game_types: None,
                    game_type_options: None,
                    player_types: None,
                    player_type_names: None,
                    tournament_types: None,
                    tournament_type_options: None,
                    version: ClientMageVersion::new(1, 4, 64, "", "V1"),
                },
                user_data_response: response,
                user_data_accepted: Some(true),
            },
        };

        let primary_connection = xmage_jboss_remoting::RemotingConnection::connect(
            primary_address,
            Duration::from_secs(2),
            Duration::from_millis(100),
            xmage_java_ser::DecodeLimits::default(),
        )
        .unwrap();
        let primary_rpc = MageServerRpcSession::new(primary_connection, "runtime-session");
        let lease = CallbackLease::new(
            "runtime-lease",
            "runtime-pinger",
            "runtime-session",
            60_000,
        );
        let runtime = SessionRuntime::start(
            primary_rpc,
            connected,
            lease,
            SessionRuntimeConfig::default(),
            Instant::now(),
        )
        .unwrap();

        let shutdown = runtime.shutdown().unwrap_err();
        assert!(shutdown.issues.iter().any(|issue| issue.operation == "removeListener"));
        assert!(
            shutdown.issues.iter().any(|issue| {
                issue.operation == "disconnect callback lease"
                    && issue.message.contains("skipped because listener removal was not confirmed")
            })
        );

        primary_server.join().unwrap();
        callback_server.join().unwrap();
    }

    #[test]
    fn callback_recovery_queues_stream_open_without_waiting_for_primary_worker() {
        use std::io::Write;
        fn empty_response(session_id: &str) -> RpcResponse {
            let builder = InvocationBuilder::new();
            let message = builder
                .build_response(Some(session_id), false, None, None)
                .unwrap();
            let envelope = xmage_jboss_remoting::decode_invocation_response(
                &message.graph,
                message.root,
            )
            .unwrap();
            RpcResponse {
                graph: message.graph,
                envelope,
            }
        }

        fn read_action(stream: &mut TcpStream) -> (u8, String) {
            let mut header = [0u8; 3];
            stream.read_exact(&mut header).unwrap();
            let length = u16::from_be_bytes([header[1], header[2]]) as usize;
            let mut listener_id = vec![0u8; length];
            stream.read_exact(&mut listener_id).unwrap();
            (header[0], String::from_utf8(listener_id).unwrap())
        }

        let primary_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let primary_address = primary_listener.local_addr().unwrap();
        let (request_seen_tx, request_seen_rx) = mpsc::channel();
        let (release_primary_tx, release_primary_rx) = mpsc::channel();
        let primary_server = thread::spawn(move || {
            let (stream, _) = primary_listener.accept().unwrap();
            let mut connection = xmage_jboss_remoting::RemotingConnection::handshake(
                stream,
                Duration::from_secs(2),
                xmage_java_ser::DecodeLimits::default(),
            )
            .unwrap();
            connection
                .set_read_timeout(Some(Duration::from_secs(2)))
                .unwrap();

            let xmage_jboss_remoting::RemotingRecord::Message {
                payload, decoded, ..
            } = connection.receive_record().unwrap()
            else {
                panic!("expected callback stream-open RPC");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            assert_eq!(request.session_id.as_deref(), Some("runtime-session"));
            assert_eq!(request.subsystem.as_deref(), Some(xmage_jboss_remoting::CALLBACK_SUBSYSTEM));
            assert!(request.argument.is_none());
            request_seen_tx.send(()).unwrap();

            // Hold the response open until the test has polled recovery twice.
            // The event-polling caller must not wait for this lower-QoS worker.
            release_primary_rx
                .recv_timeout(Duration::from_secs(2))
                .expect("test did not release the pending stream-open RPC");
            drop(connection);
        });

        let callback_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let callback_address = callback_listener.local_addr().unwrap();
        let callback_server = thread::spawn(move || {
            let (mut initial_control, _) = callback_listener.accept().unwrap();
            assert_eq!(read_action(&mut initial_control), (2, "runtime-listener".into()));
            let mut byte = [0u8; 1];
            assert_eq!(initial_control.read(&mut byte).unwrap(), 0);

            let (mut recovered_control, _) = callback_listener.accept().unwrap();
            assert_eq!(read_action(&mut recovered_control), (3, "runtime-listener".into()));
            recovered_control.write_all(&[1]).unwrap();
            recovered_control.flush().unwrap();
            assert_eq!(recovered_control.read(&mut byte).unwrap(), 0);
        });

        let mut callback_transport = CallbackTransport::connect(
            CallbackTransportConfig::new(
                callback_address,
                "runtime-listener",
                "127.0.0.1",
                45678,
                "runtime-session",
            )
            .with_timeouts(Duration::from_secs(2), Duration::from_secs(2)),
        )
        .unwrap();
        callback_transport.set_listener_registered(true);
        let connected = ConnectedUserSession {
            callback_transport,
            callback_registration: CallbackTransportRegistration {
                add_listener_response: empty_response("runtime-session"),
                stream_open_response: empty_response("runtime-session"),
            },
            login: UserLoginResult {
                connect_user_response: empty_response("runtime-session"),
                server_state_response: empty_response("runtime-session"),
                server_state: ServerStateView {
                    cards_content_version: 0,
                    expansions_content_version: 0,
                    test_mode: false,
                    deck_types: Vec::new(),
                    draft_cubes: Vec::new(),
                    game_types: None,
                    game_type_options: None,
                    player_types: None,
                    player_type_names: None,
                    tournament_types: None,
                    tournament_type_options: None,
                    version: ClientMageVersion::new(1, 4, 64, "", "V1"),
                },
                user_data_response: empty_response("runtime-session"),
                user_data_accepted: Some(true),
            },
        };

        let primary_connection = xmage_jboss_remoting::RemotingConnection::connect(
            primary_address,
            Duration::from_secs(2),
            Duration::from_millis(100),
            xmage_java_ser::DecodeLimits::default(),
        )
        .unwrap();
        let primary_rpc = MageServerRpcSession::new(primary_connection, "runtime-session");
        let lease = CallbackLease::new(
            "runtime-lease",
            "runtime-pinger",
            "runtime-session",
            60_000,
        );
        let mut runtime = SessionRuntime::start(
            primary_rpc,
            connected,
            lease,
            SessionRuntimeConfig::default(),
            Instant::now(),
        )
        .unwrap();

        let recovery_started = Instant::now();
        runtime.lifecycle = SessionRuntimeLifecycle::CallbackNeedsRecovery;
        runtime.callback_recovery_retry_at = Some(recovery_started);
        assert_eq!(
            runtime
                .recover_callback_transport_at_with_time(recovery_started, 123_456)
                .unwrap(),
            CallbackRecoveryEvent::InProgress
        );
        request_seen_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("the stream-open command was not sent to the RPC worker");

        assert_eq!(
            runtime
                .recover_callback_transport_at_with_time(Instant::now(), 123_457)
                .unwrap(),
            CallbackRecoveryEvent::InProgress,
            "a pending stream-open response must be polled, never synchronously awaited"
        );

        release_primary_tx.send(()).unwrap();
        let mut reconnect_required = None;
        for _ in 0..100 {
            match runtime.recover_callback_transport_at_with_time(Instant::now(), 123_458) {
                Ok(CallbackRecoveryEvent::ReconnectRequired { error }) => {
                    reconnect_required = Some(error);
                    break;
                }
                Ok(CallbackRecoveryEvent::InProgress) => {
                    thread::sleep(Duration::from_millis(10));
                }
                Ok(other) => panic!("unexpected callback recovery event: {other:?}"),
                Err(error) => panic!("callback recovery poll failed: {error}"),
            }
        }
        assert!(
            reconnect_required
                .as_deref()
                .is_some_and(|error| !error.is_empty()),
            "a failed primary stream-open must require a fresh authenticated session"
        );
        assert_eq!(runtime.lifecycle(), SessionRuntimeLifecycle::ReconnectRequired);
        assert!(!runtime.primary_rpc_usable);

        let shutdown = runtime.shutdown().unwrap_err();
        assert!(shutdown.issues.iter().any(|issue| {
            issue.operation == "primary RPC cleanup"
                && issue.message.contains("primary response stream is unavailable or ambiguous")
        }));
        assert!(
            !shutdown.issues.iter().any(|issue| {
                issue.operation == "removeListener"
                    || issue.operation == "disconnect callback lease"
            }),
            "no RPC cleanup command should be queued on the desynchronized stream"
        );

        primary_server.join().unwrap();
        callback_server.join().unwrap();
    }

    #[test]
    fn callback_stream_open_reply_is_completed_by_a_later_nonblocking_poll() {
        fn empty_response(session_id: &str) -> RpcResponse {
            let builder = InvocationBuilder::new();
            let message = builder
                .build_response(Some(session_id), false, None, None)
                .unwrap();
            let envelope = xmage_jboss_remoting::decode_invocation_response(
                &message.graph,
                message.root,
            )
            .unwrap();
            RpcResponse {
                graph: message.graph,
                envelope,
            }
        }

        fn read_action(stream: &mut TcpStream) -> (u8, String) {
            let mut header = [0u8; 3];
            stream.read_exact(&mut header).unwrap();
            let length = u16::from_be_bytes([header[1], header[2]]) as usize;
            let mut listener_id = vec![0u8; length];
            stream.read_exact(&mut listener_id).unwrap();
            (header[0], String::from_utf8(listener_id).unwrap())
        }

        let callback_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let callback_address = callback_listener.local_addr().unwrap();
        let callback_server = thread::spawn(move || {
            use std::io::Write;

            let (mut initial_control, _) = callback_listener.accept().unwrap();
            assert_eq!(read_action(&mut initial_control), (2, "runtime-listener".into()));
            drop(initial_control);

            let (mut recovered_control, _) = callback_listener.accept().unwrap();
            recovered_control
                .set_read_timeout(Some(Duration::from_secs(2)))
                .unwrap();
            assert_eq!(read_action(&mut recovered_control), (3, "runtime-listener".into()));
            recovered_control.write_all(&[1]).unwrap();
            recovered_control.write_all(&[4]).unwrap();
            recovered_control.flush().unwrap();

            let (mut callback, _) = callback_listener.accept().unwrap();
            assert_eq!(read_action(&mut callback), (4, "runtime-listener".into()));
            let mut header = [0u8; 4];
            callback.read_exact(&mut header).unwrap();
            assert_eq!(header, [0xac, 0xed, 0x00, 0x05]);
            callback.write_all(&header).unwrap();
            callback.flush().unwrap();

            let mut byte = [0u8; 1];
            assert_eq!(callback.read(&mut byte).unwrap(), 0);
            assert_eq!(recovered_control.read(&mut byte).unwrap(), 0);
        });

        let mut callback_transport = CallbackTransport::connect(
            CallbackTransportConfig::new(
                callback_address,
                "runtime-listener",
                "127.0.0.1",
                45678,
                "runtime-session",
            )
            .with_timeouts(Duration::from_secs(2), Duration::from_secs(2)),
        )
        .unwrap();
        callback_transport.set_listener_registered(true);
        let connected = ConnectedUserSession {
            callback_transport,
            callback_registration: CallbackTransportRegistration {
                add_listener_response: empty_response("runtime-session"),
                stream_open_response: empty_response("runtime-session"),
            },
            login: UserLoginResult {
                connect_user_response: empty_response("runtime-session"),
                server_state_response: empty_response("runtime-session"),
                server_state: ServerStateView {
                    cards_content_version: 0,
                    expansions_content_version: 0,
                    test_mode: false,
                    deck_types: Vec::new(),
                    draft_cubes: Vec::new(),
                    game_types: None,
                    game_type_options: None,
                    player_types: None,
                    player_type_names: None,
                    tournament_types: None,
                    tournament_type_options: None,
                    version: ClientMageVersion::new(1, 4, 64, "", "V1"),
                },
                user_data_response: empty_response("runtime-session"),
                user_data_accepted: Some(true),
            },
        };

        let now = Instant::now();
        let lease = CallbackLease::new(
            "runtime-lease",
            "runtime-pinger",
            "runtime-session",
            60_000,
        );
        let (application_tx, _application_rx) = mpsc::sync_channel(RPC_QUEUE_CAPACITY);
        let (control_tx, _control_rx) = mpsc::sync_channel(RPC_CONTROL_QUEUE_CAPACITY);
        let (reply_tx, reply_rx) = mpsc::channel();
        let mut runtime = SessionRuntime {
            connected: Some(connected),
            lease_schedule: CallbackLeaseSchedule::new(&lease, now).unwrap(),
            lease,
            config: SessionRuntimeConfig::default(),
            lifecycle: SessionRuntimeLifecycle::CallbackNeedsRecovery,
            primary_rpc_usable: true,
            rpc_commands: application_tx,
            rpc_control_commands: control_tx,
            rpc_worker: None,
            renewal_in_flight: None,
            callback_stream_open_in_flight: Some(reply_rx),
            renewal_attempts: 0,
            callback_recovery_attempts: 0,
            callback_recovery_retry_at: None,
            gap_deadline_expected: None,
            gap_deadline: None,
        };

        runtime
            .connected
            .as_mut()
            .unwrap()
            .callback_transport
            .reconnect_control()
            .unwrap();

        let control_deadline = Instant::now() + Duration::from_secs(2);
        let mut callback_socket_opened = false;
        while Instant::now() < control_deadline {
            assert_eq!(
                runtime
                    .recover_callback_transport_at_with_time(Instant::now(), 123_456)
                    .unwrap(),
                CallbackRecoveryEvent::InProgress
            );
            if runtime
                .connected
                .as_ref()
                .unwrap()
                .callback_transport
                .has_callback_socket()
            {
                callback_socket_opened = true;
                break;
            }
            thread::sleep(Duration::from_millis(10));
        }
        assert!(
            callback_socket_opened,
            "recovery polling must consume CREATE_CALLBACK_SOCKET while the RPC reply is still withheld"
        );

        reply_tx.send(Ok(empty_response("runtime-session"))).unwrap();
        assert_eq!(
            runtime
                .recover_callback_transport_at_with_time(Instant::now(), 123_457)
                .unwrap(),
            CallbackRecoveryEvent::Recovered
        );
        assert!(
            !runtime
                .connected
                .as_ref()
                .unwrap()
                .callback_registration
                .stream_open_response
                .is_exception()
        );
        assert_eq!(runtime.lifecycle(), SessionRuntimeLifecycle::Active);
        runtime
            .connected
            .as_mut()
            .unwrap()
            .callback_transport
            .shutdown();

        drop(runtime);
        callback_server.join().unwrap();
    }

    #[test]
    fn rpc_worker_application_barrier_waits_for_queued_calls() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();
        let (first_seen_tx, first_seen_rx) = mpsc::channel();
        let (release_first_tx, release_first_rx) = mpsc::channel();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection = xmage_jboss_remoting::RemotingConnection::handshake(
                stream,
                Duration::from_secs(2),
                xmage_java_ser::DecodeLimits::default(),
            )
            .unwrap();
            assert_eq!(read_rpc_method_and_first_string(&mut connection), "first");
            first_seen_tx.send(()).unwrap();
            release_first_rx.recv().unwrap();
            send_rpc_ack(&mut connection);
            assert_eq!(read_rpc_method_and_first_string(&mut connection), "second");
            send_rpc_ack(&mut connection);
        });

        let connection = xmage_jboss_remoting::RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            xmage_java_ser::DecodeLimits::default(),
        )
        .unwrap();
        let session = MageServerRpcSession::new(connection, "worker-session");
        let (app_tx, app_rx) = mpsc::sync_channel(RPC_QUEUE_CAPACITY);
        let (_control_tx, control_rx) = mpsc::sync_channel(RPC_CONTROL_QUEUE_CAPACITY);
        let worker = thread::spawn(move || run_rpc_worker(session, control_rx, app_rx));

        let (first_reply, first_result) = mpsc::channel();
        app_tx.send(RpcCommand::Call {
            method: "ping".to_owned(),
            arguments: vec![
                RpcArgument::String("first".to_owned()),
                RpcArgument::String("session".to_owned()),
            ],
            reply: first_reply,
        }).unwrap();
        first_seen_rx
            .recv_timeout(Duration::from_secs(3))
            .expect("worker did not start the first app RPC");

        let (second_reply, second_result) = mpsc::channel();
        app_tx.send(RpcCommand::Call {
            method: "ping".to_owned(),
            arguments: vec![
                RpcArgument::String("second".to_owned()),
                RpcArgument::String("session".to_owned()),
            ],
            reply: second_reply,
        }).unwrap();

        // Release the in-flight first call before sending the barrier: the
        // application queue has capacity one, so enqueueing the barrier while
        // the second call occupies it would block this test thread.
        release_first_tx.send(()).unwrap();

        let (barrier_reply, barrier_result) = mpsc::channel();
        app_tx.send(RpcCommand::ApplicationBarrier { reply: barrier_reply }).unwrap();

        let first_response = first_result
            .recv_timeout(Duration::from_secs(3))
            .expect("first queued app RPC did not complete");
        assert!(first_response.is_ok(), "first queued app RPC failed: {first_response:?}");
        let second_response = second_result
            .recv_timeout(Duration::from_secs(3))
            .expect("second queued app RPC did not complete");
        assert!(second_response.is_ok(), "second queued app RPC failed: {second_response:?}");
        barrier_result
            .recv_timeout(Duration::from_secs(3))
            .expect("application barrier did not run after queued RPCs");

        drop(app_tx);
        drop(_control_tx);
        worker.join().unwrap();
        server.join().unwrap();
    }

    #[test]
    fn rpc_worker_prioritizes_lease_control_before_queued_app_calls() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();
        let (first_seen_tx, first_seen_rx) = mpsc::channel();
        let (release_first_tx, release_first_rx) = mpsc::channel();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection = xmage_jboss_remoting::RemotingConnection::handshake(
                stream,
                Duration::from_secs(2),
                xmage_java_ser::DecodeLimits::default(),
            )
            .unwrap();

            assert_eq!(read_rpc_method_and_first_string(&mut connection), "first");
            first_seen_tx.send(()).unwrap();
            release_first_rx.recv().unwrap();
            send_rpc_ack(&mut connection);

            assert_eq!(read_rpc_method_and_first_string(&mut connection), "control");
            send_rpc_ack(&mut connection);

            assert_eq!(
                read_rpc_method_and_first_string(&mut connection),
                "app-queued"
            );
            send_rpc_ack(&mut connection);
        });

        let connection = xmage_jboss_remoting::RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            xmage_java_ser::DecodeLimits::default(),
        )
        .unwrap();
        let session = MageServerRpcSession::new(connection, "worker-session");
        let (app_tx, app_rx) = mpsc::sync_channel(RPC_QUEUE_CAPACITY);
        let (control_tx, control_rx) = mpsc::sync_channel(RPC_CONTROL_QUEUE_CAPACITY);
        let worker = thread::spawn(move || run_rpc_worker(session, control_rx, app_rx));

        let (first_reply, first_result) = mpsc::channel();
        app_tx
            .send(RpcCommand::Call {
                method: "ping".to_owned(),
                arguments: vec![
                    RpcArgument::String("first".to_owned()),
                    RpcArgument::String("session".to_owned()),
                ],
                reply: first_reply,
            })
            .unwrap();
        first_seen_rx.recv().unwrap();

        let (app_reply, app_result) = mpsc::channel();
        app_tx
            .send(RpcCommand::Call {
                method: "ping".to_owned(),
                arguments: vec![
                    RpcArgument::String("app-queued".to_owned()),
                    RpcArgument::String("session".to_owned()),
                ],
                reply: app_reply,
            })
            .unwrap();

        let (control_reply, control_result) = mpsc::channel();
        control_tx
            .send(RpcCommand::Call {
                method: "ping".to_owned(),
                arguments: vec![
                    RpcArgument::String("control".to_owned()),
                    RpcArgument::String("session".to_owned()),
                ],
                reply: control_reply,
            })
            .unwrap();

        release_first_tx.send(()).unwrap();
        assert_eq!(
            first_result
                .recv()
                .unwrap()
                .unwrap()
                .result_string()
                .as_deref(),
            Some("ack")
        );
        assert_eq!(
            control_result
                .recv()
                .unwrap()
                .unwrap()
                .result_string()
                .as_deref(),
            Some("ack")
        );
        assert_eq!(
            app_result
                .recv()
                .unwrap()
                .unwrap()
                .result_string()
                .as_deref(),
            Some("ack")
        );

        drop(app_tx);
        drop(control_tx);
        worker.join().unwrap();
        server.join().unwrap();
    }

    #[test]
    fn rpc_worker_rechecks_control_queue_after_receiving_an_app_call() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();
        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection = xmage_jboss_remoting::RemotingConnection::handshake(
                stream,
                Duration::from_secs(2),
                xmage_java_ser::DecodeLimits::default(),
            )
            .unwrap();

            assert_eq!(
                read_rpc_method_and_first_string(&mut connection),
                "late-control"
            );
            send_rpc_ack(&mut connection);
            assert_eq!(
                read_rpc_method_and_first_string(&mut connection),
                "waiting-app"
            );
            send_rpc_ack(&mut connection);
        });

        let connection = xmage_jboss_remoting::RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            xmage_java_ser::DecodeLimits::default(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "worker-session");
        let (control_tx, control_rx) = mpsc::sync_channel(RPC_CONTROL_QUEUE_CAPACITY);
        let mut control_open = true;

        // Model recv_timeout() already returning this app command. A lease
        // renewal arrives just before the worker starts writing it.
        let (app_reply, app_result) = mpsc::channel();
        let app_command = RpcCommand::Call {
            method: "ping".to_owned(),
            arguments: vec![
                RpcArgument::String("waiting-app".to_owned()),
                RpcArgument::String("session".to_owned()),
            ],
            reply: app_reply,
        };

        let (control_reply, control_result) = mpsc::channel();
        control_tx
            .send(RpcCommand::Call {
                method: "ping".to_owned(),
                arguments: vec![
                    RpcArgument::String("late-control".to_owned()),
                    RpcArgument::String("session".to_owned()),
                ],
                reply: control_reply,
            })
            .unwrap();

        assert!(execute_application_command(
            &mut session,
            &control_rx,
            &mut control_open,
            app_command,
        ));
        assert_eq!(
            control_result
                .recv_timeout(Duration::from_secs(3))
                .unwrap()
                .unwrap()
                .result_string()
                .as_deref(),
            Some("ack")
        );
        assert_eq!(
            app_result
                .recv_timeout(Duration::from_secs(3))
                .unwrap()
                .unwrap()
                .result_string()
                .as_deref(),
            Some("ack")
        );

        drop(control_tx);
        server.join().unwrap();
    }

    #[test]
    fn gap_deadline_restarts_when_the_missing_message_id_changes() {
        let start = Instant::now();
        let timeout = Duration::from_secs(2);
        let mut tracked_expected = None;
        let mut deadline = None;

        refresh_gap_deadline(1, 1, timeout, start, &mut tracked_expected, &mut deadline).unwrap();
        assert_eq!(tracked_expected, Some(1));
        assert_eq!(deadline, Some(start + timeout));

        // The same gap does not keep extending just because poll() runs.
        refresh_gap_deadline(
            1,
            1,
            timeout,
            start + Duration::from_millis(500),
            &mut tracked_expected,
            &mut deadline,
        ).unwrap();
        assert_eq!(deadline, Some(start + timeout));

        // When the old missing ID arrives and exposes a new gap, start a full
        // deadline window for that new expected ID.
        refresh_gap_deadline(
            1,
            3,
            timeout,
            start + Duration::from_millis(500),
            &mut tracked_expected,
            &mut deadline,
        ).unwrap();
        assert_eq!(tracked_expected, Some(3));
        assert_eq!(deadline, Some(start + Duration::from_millis(2_500)));

        refresh_gap_deadline(
            0,
            3,
            timeout,
            start + Duration::from_secs(1),
            &mut tracked_expected,
            &mut deadline,
        ).unwrap();
        assert_eq!(tracked_expected, None);
        assert_eq!(deadline, None);
    }

    #[test]
    fn gap_deadline_overflow_is_reported_without_skipping_the_gap() {
        let now = Instant::now();
        let mut tracked_expected = None;
        let mut deadline = None;

        let error = refresh_gap_deadline(
            1,
            7,
            Duration::MAX,
            now,
            &mut tracked_expected,
            &mut deadline,
        )
        .unwrap_err();

        assert_eq!(error.requested_delay, Duration::MAX);
        assert_eq!(tracked_expected, None);
        assert_eq!(deadline, None);
    }

    #[test]
    fn failed_callback_registration_rollback_keeps_listener_cleanup_eligible() {
        let error = SessionRuntimeError::Rpc(RpcError::CallbackRegistrationCleanupFailed {
            operation: "open callback stream",
            failure: Box::new(RpcError::InvalidServerState),
            cleanup: Box::new(RpcError::InvalidServerState),
        });
        assert!(callback_registration_may_be_active(&error));
        let incomplete = SessionRuntimeError::Rpc(RpcError::CallbackRegistrationIncomplete {
            operation: "open callback stream",
            failure: Box::new(RpcError::Connection(ConnectionError::Closed)),
        });
        assert!(callback_registration_may_be_active(&incomplete));
        assert_eq!(
            classify_rpc_failure(match &incomplete {
                SessionRuntimeError::Rpc(error) => error,
                _ => unreachable!(),
            }),
            RuntimeRpcFailureClass::ReconnectRequired
        );
        assert!(!callback_registration_may_be_active(
            &SessionRuntimeError::Rpc(RpcError::InvalidServerState)
        ));
    }

    #[test]
    fn callback_dispatch_backpressure_does_not_require_session_recovery() {
        let error = CallbackTransportError::CallbackPoll(CallbackPollError::Dispatch(
            CallbackDispatchError {
                kind: CallbackDispatchErrorKind::QueueFull { limit: 1 },
                callback: Box::new(test_callback(2)),
            },
        ));

        assert!(callback_error_is_backpressure(&error));
        assert!(!callback_error_needs_recovery(&error));

        let unrecoverable = CallbackTransportError::CallbackPoll(CallbackPollError::Dispatch(
            CallbackDispatchError {
                kind: CallbackDispatchErrorKind::Reorder(ReorderError::GapTooLarge {
                    expected: 2,
                    received: 10_000,
                }),
                callback: Box::new(test_callback(10_000)),
            },
        ));
        assert!(!callback_error_is_backpressure(&unrecoverable));
        assert!(!callback_error_needs_recovery(&unrecoverable));
    }

    #[test]
    fn typed_prompt_response_arguments_match_the_pinned_mage_server_catalog() {
        let session_id = "prompt-session".to_owned();
        let cases: [(&str, Vec<RpcArgument>); 4] = [
            (
                "sendPlayerBoolean",
                vec![
                    RpcArgument::Uuid(0x1234),
                    RpcArgument::String(session_id.clone()),
                    RpcArgument::Boolean(true),
                ],
            ),
            (
                "sendPlayerInteger",
                vec![
                    RpcArgument::Uuid(0x1234),
                    RpcArgument::String(session_id.clone()),
                    RpcArgument::Integer(7),
                ],
            ),
            (
                "sendPlayerString",
                vec![
                    RpcArgument::Uuid(0x1234),
                    RpcArgument::String(session_id.clone()),
                    RpcArgument::String("selected".to_owned()),
                ],
            ),
            (
                "sendPlayerUUID",
                vec![
                    RpcArgument::Uuid(0x1234),
                    RpcArgument::String(session_id),
                    RpcArgument::Uuid(0x5678),
                ],
            ),
        ];

        for (method, arguments) in cases {
            let result = InvocationBuilder::new().build_mage_server_call_from_catalog(
                method,
                &arguments,
                "transport-session",
                &[],
            );
            assert!(
                result.is_ok(),
                "{method} arguments should match schema: {result:?}"
            );
        }
    }

    #[test]
    fn typed_mana_response_uses_only_pinned_mana_type_constants() {
        let constants = [
            ManaType::Black,
            ManaType::Blue,
            ManaType::Green,
            ManaType::Red,
            ManaType::White,
            ManaType::Generic,
            ManaType::Colorless,
        ];
        for mana_type in constants {
            assert_eq!(
                ManaType::from_java_constant(mana_type.java_constant()),
                Some(mana_type)
            );
            let args = vec![
                RpcArgument::Uuid(0x1234),
                RpcArgument::Uuid(0x5678),
                RpcArgument::String("player-session".into()),
                RpcArgument::Enum {
                    class_name: "mage.constants.ManaType".into(),
                    constant: mana_type.java_constant().to_owned(),
                },
            ];
            let result = InvocationBuilder::new().build_mage_server_call_from_catalog(
                "sendPlayerManaType",
                &args,
                "transport-session",
                &[],
            );
            assert!(
                result.is_ok(),
                "{mana_type:?} should match the pinned schema"
            );
        }
        assert_eq!(ManaType::from_java_constant("SNOW"), None);
    }

    #[test]
    fn callback_recovery_backoff_is_exponential_and_bounded() {
        let config = SessionRuntimeConfig::default();
        assert_eq!(
            config.callback_recovery_retry_delay(1),
            Duration::from_millis(250)
        );
        assert_eq!(
            config.callback_recovery_retry_delay(2),
            Duration::from_millis(500)
        );
        assert_eq!(
            config.callback_recovery_retry_delay(3),
            Duration::from_secs(1)
        );
        assert_eq!(
            config.callback_recovery_retry_delay(4),
            Duration::from_secs(2)
        );
        assert_eq!(
            config.callback_recovery_retry_delay(5),
            Duration::from_secs(4)
        );
        assert_eq!(
            config.callback_recovery_retry_delay(6),
            Duration::from_secs(4)
        );

        let custom = config.with_callback_recovery_retry(
            Duration::from_millis(100),
            Duration::from_millis(300),
            2,
        );
        assert_eq!(
            custom.callback_recovery_retry_delay(1),
            Duration::from_millis(100)
        );
        assert_eq!(
            custom.callback_recovery_retry_delay(2),
            Duration::from_millis(200)
        );
        assert_eq!(
            custom.callback_recovery_retry_delay(3),
            Duration::from_millis(300)
        );
    }

    #[test]
    fn callback_recovery_retry_deadline_overflow_fails_runtime() {
        let now = Instant::now();
        let lease = CallbackLease::new("lease-session", "lease-pinger", "callback-session", 5_000);
        let (application_tx, _application_rx) = mpsc::sync_channel(RPC_QUEUE_CAPACITY);
        let (control_tx, _control_rx) = mpsc::sync_channel(RPC_CONTROL_QUEUE_CAPACITY);
        let mut runtime = SessionRuntime {
            connected: None,
            lease_schedule: CallbackLeaseSchedule::new(&lease, now).unwrap(),
            lease,
            config: SessionRuntimeConfig::default(),
            lifecycle: SessionRuntimeLifecycle::CallbackNeedsRecovery,
            primary_rpc_usable: true,
            rpc_commands: application_tx,
            rpc_control_commands: control_tx,
            rpc_worker: None,
            renewal_in_flight: None,
            callback_stream_open_in_flight: None,
            renewal_attempts: 0,
            callback_recovery_attempts: 1,
            callback_recovery_retry_at: None,
            gap_deadline_expected: None,
            gap_deadline: None,
        };

        let error = runtime
            .schedule_callback_recovery_retry(now, Duration::MAX)
            .unwrap_err();

        assert!(matches!(error, SessionRuntimeError::LeaseSchedule(_)));
        assert_eq!(runtime.lifecycle(), SessionRuntimeLifecycle::Failed);
        assert_eq!(runtime.callback_recovery_deadline(), None);
    }

    #[test]
    fn callback_recovery_renews_due_lease_during_backoff() {
        let now = Instant::now();
        let retry_at = now + Duration::from_secs(2);
        let lease = CallbackLease::new("lease-session", "lease-pinger", "callback-session", 5_000);
        let lease_established_at = now - Duration::from_secs(6);
        let (application_tx, _application_rx) = mpsc::sync_channel(RPC_QUEUE_CAPACITY);
        let (control_tx, control_rx) = mpsc::sync_channel(RPC_CONTROL_QUEUE_CAPACITY);
        let (observed_tx, observed_rx) = mpsc::channel();

        let worker = thread::spawn(move || {
            let command = control_rx
                .recv_timeout(Duration::from_secs(2))
                .expect("recovery did not schedule the overdue lease renewal");
            let RpcCommand::RenewLease {
                lease,
                timestamp_ms,
                reply,
            } = command
            else {
                panic!("expected a lease-renewal command during callback recovery");
            };
            observed_tx
                .send((lease.lease_session_id().to_owned(), timestamp_ms))
                .unwrap();
            reply.send(Ok(Instant::now())).unwrap();
        });

        let mut runtime = SessionRuntime {
            connected: None,
            lease: lease.clone(),
            lease_schedule: CallbackLeaseSchedule::new(&lease, lease_established_at).unwrap(),
            config: SessionRuntimeConfig::default(),
            lifecycle: SessionRuntimeLifecycle::CallbackNeedsRecovery,
            primary_rpc_usable: true,
            rpc_commands: application_tx,
            rpc_control_commands: control_tx,
            rpc_worker: None,
            renewal_in_flight: None,
            callback_stream_open_in_flight: None,
            renewal_attempts: 0,
            callback_recovery_attempts: 1,
            callback_recovery_retry_at: Some(retry_at),
            gap_deadline_expected: None,
            gap_deadline: None,
        };

        assert_eq!(
            runtime.next_deadline(),
            Some(runtime.lease_schedule.deadline()),
            "lease renewal must wake the caller before the later callback retry"
        );
        assert!(runtime.next_deadline().unwrap() < retry_at);

        assert_eq!(
            runtime
                .recover_callback_transport_at_with_time(now, 123_456)
                .unwrap(),
            CallbackRecoveryEvent::NotDue { retry_at }
        );
        assert_eq!(
            observed_rx.recv_timeout(Duration::from_secs(2)).unwrap(),
            ("lease-session".to_owned(), 123_456)
        );
        worker.join().unwrap();

        let completion_check = Instant::now() + Duration::from_millis(1);
        assert_eq!(
            runtime
                .recover_callback_transport_at_with_time(completion_check, 123_457)
                .unwrap(),
            CallbackRecoveryEvent::NotDue { retry_at }
        );
        assert!(runtime.renewal_in_flight.is_none());
        assert!(
            runtime.lease_schedule.deadline() > completion_check,
            "successful renewal must reset the negotiated lease deadline"
        );
        assert_eq!(runtime.next_deadline(), Some(retry_at));
    }

    #[test]
    fn callback_recovery_failures_are_classified_without_replaying_primary_rpc() {
        let transient_socket =
            SessionRuntimeError::CallbackSocketRecovery(BisocketError::Io(io::Error::new(
                io::ErrorKind::ConnectionRefused,
                "temporary secondary listener refusal",
            )));
        assert_eq!(
            classify_callback_recovery_failure(
                &transient_socket,
                SessionRuntimeLifecycle::CallbackNeedsRecovery,
            ),
            CallbackRecoveryFailureClass::Transient
        );

        let primary_timeout =
            SessionRuntimeError::Rpc(RpcError::Connection(ConnectionError::Io(io::Error::new(
                io::ErrorKind::TimedOut,
                "primary response outcome is ambiguous",
            ))));
        assert_eq!(
            classify_callback_recovery_failure(
                &primary_timeout,
                SessionRuntimeLifecycle::CallbackNeedsRecovery,
            ),
            CallbackRecoveryFailureClass::ReconnectRequired
        );

        let invalid_control =
            SessionRuntimeError::CallbackSocketRecovery(BisocketError::UnexpectedCommand(99));
        assert_eq!(
            classify_callback_recovery_failure(
                &invalid_control,
                SessionRuntimeLifecycle::CallbackNeedsRecovery,
            ),
            CallbackRecoveryFailureClass::Terminal
        );

        assert_eq!(
            classify_callback_recovery_failure(
                &SessionRuntimeError::RpcQueueFull,
                SessionRuntimeLifecycle::CallbackNeedsRecovery,
            ),
            CallbackRecoveryFailureClass::Transient
        );
    }

    #[test]
    fn keep_games_shutdown_uses_original_callback_session_marker() {
        assert_eq!(
            shutdown_callback_session_id("callback-session", false),
            "callback-session"
        );
        assert_eq!(
            shutdown_callback_session_id("callback-session", true),
            "keep_my_old_session"
        );
    }

    #[test]
    fn retry_backoff_is_exponential_and_bounded() {
        let config = SessionRuntimeConfig::default();
        assert_eq!(config.retry_delay(1), Duration::from_millis(250));
        assert_eq!(config.retry_delay(2), Duration::from_millis(500));
        assert_eq!(config.retry_delay(3), Duration::from_secs(1));
        assert_eq!(config.retry_delay(4), Duration::from_secs(2));
        assert_eq!(config.retry_delay(5), Duration::from_secs(2));
        assert_eq!(config.retry_delay(0), Duration::from_millis(250));
    }

    #[test]
    fn primary_rpc_failures_are_classified_without_unsafe_replay() {
        let would_block = RpcError::Connection(ConnectionError::Io(io::Error::new(
            io::ErrorKind::WouldBlock,
            "test would-block",
        )));
        let interrupted = RpcError::Connection(ConnectionError::Io(io::Error::new(
            io::ErrorKind::Interrupted,
            "test interrupted",
        )));
        let timed_out = RpcError::Connection(ConnectionError::Io(io::Error::new(
            io::ErrorKind::TimedOut,
            "test timeout",
        )));
        for error in [&would_block, &interrupted, &timed_out] {
            assert_eq!(
                classify_rpc_failure(error),
                RuntimeRpcFailureClass::ReconnectRequired
            );
        }
        assert_eq!(
            classify_rpc_failure(&RpcError::ServerClosed),
            RuntimeRpcFailureClass::ReconnectRequired
        );
        assert_eq!(
            classify_rpc_failure(&RpcError::AuthenticationRejected),
            RuntimeRpcFailureClass::Terminal
        );
    }
}
