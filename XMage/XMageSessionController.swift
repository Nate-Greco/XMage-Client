#if os(macOS)
import Combine
import Foundation

public enum XMageSessionStreamEvent: Sendable {
    case callback(XMageNativeEvent)
    case failure(String)
}

/// App-facing asynchronous owner for one native XMage session.
///
/// All native socket polling runs on a detached task. UI state is published on
/// the main actor. The controller does not retain credentials after connect;
/// XMageNativeSession copies the configuration into Rust during startup.
@MainActor
public final class XMageSessionController: ObservableObject {
    @Published public private(set) var isConnecting = false
    @Published public private(set) var isConnected = false
    @Published public private(set) var latestEvent: XMageNativeEvent?
    @Published public private(set) var events: [XMageNativeEvent] = []
    @Published public private(set) var lastError: String?

    private var nativeSession: XMageNativeSession?
    private var pollTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var streamContinuation: AsyncStream<XMageSessionStreamEvent>.Continuation?

    public init() {}

    /// Starts callback-first user login and the Rust session runtime.
    /// This method suspends while networking starts; call it from a Task, not
    /// synchronously in a SwiftUI view body.
    public func connect(options: XMageNativeConnectionOptions) async throws {
        await disconnect()
        isConnecting = true
        lastError = nil
        latestEvent = nil
        events = []

        do {
            let session = try await Task.detached(priority: .userInitiated) {
                try XMageNativeSession(options: options)
            }.value

            let stream = AsyncStream<XMageSessionStreamEvent>.makeStream(
                bufferingPolicy: .bufferingNewest(256)
            )
            nativeSession = session
            streamContinuation = stream.continuation
            isConnecting = false
            isConnected = true

            eventTask = Task { @MainActor [weak self] in
                for await event in stream.stream {
                    guard let self else { return }
                    switch event {
                    case .callback(let callback):
                        self.latestEvent = callback
                        self.events.append(callback)
                        if self.events.count > 250 {
                            self.events.removeFirst(self.events.count - 250)
                        }
                    case .failure(let message):
                        self.lastError = message
                        self.isConnected = false
                    }
                }
            }

            pollTask = Task.detached(priority: .userInitiated) {
                defer { stream.continuation.finish() }
                do {
                    while !Task.isCancelled {
                        if let event = try session.nextEvent() {
                            stream.continuation.yield(.callback(event))
                        } else {
                            // poll() is nonblocking when no network data is
                            // ready. A short sleep prevents a busy-spin while
                            // preserving responsive callback delivery.
                            try await Task.sleep(nanoseconds: 10_000_000)
                        }
                    }
                } catch {
                    stream.continuation.yield(.failure(error.localizedDescription))
                }

                try? session.shutdown()
            }
        } catch {
            isConnecting = false
            isConnected = false
            lastError = error.localizedDescription
            throw error
        }
    }

    /// Stops polling and asks Rust to remove the listener, close callback
    /// sockets, release the callback lease and close the primary RPC socket.
    public func disconnect() async {
        pollTask?.cancel()
        if let pollTask {
            await pollTask.value
        }
        pollTask = nil
        eventTask?.cancel()
        eventTask = nil
        streamContinuation?.finish()
        streamContinuation = nil
        nativeSession = nil
        isConnecting = false
        isConnected = false
    }

    deinit {
        pollTask?.cancel()
        eventTask?.cancel()
        streamContinuation?.finish()
    }
}
#endif
