import Foundation
import Network

/// Where the connections of a local listener go.
public enum ForwardTarget: Sendable {
    /// Every connection goes to this host:port, as the SSH server resolves it.
    case fixed(host: String, port: Int)
    /// SOCKS5: the client names the destination of each connection.
    case socks5
}

/// What serves one `ForwardRule` on a connection: a local listener (`-L`, `-D`) or a server-side one (`-R`).
public protocol ForwardService: Sendable {
    /// Port in use once started; 0 before.
    var actualPort: Int { get }
    func start(on connection: SSHConnection) async throws
    /// Stops listening and drops every tunnel.
    func stop() async
}

/// Listens on a local TCP port and tunnels each accepted connection through `direct-tcpip`
/// channels of one SSH connection (what `ssh -L` and `ssh -D` do).
public final class PortForwardListener: ForwardService, @unchecked Sendable {
    public let bindHost: String
    /// Port asked for; 0 lets the system pick a free one.
    public let requestedPort: Int
    public let target: ForwardTarget
    /// Port in use once started; 0 before.
    public private(set) var actualPort = 0

    private let queue = DispatchQueue(label: "com.sshailer.forward")
    private var listener: NWListener?
    private var tunnels: [NWConnection] = []

    public init(bindHost: String = "127.0.0.1", port: Int, target: ForwardTarget) {
        self.bindHost = bindHost
        requestedPort = port
        self.target = target
    }

    public var isRunning: Bool { queue.sync { listener != nil } }

    /// Starts listening; throws when the port cannot be bound.
    public func start(on connection: SSHConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                let parameters = NWParameters.tcp
                // No allowLocalEndpointReuse: on Darwin it sets SO_REUSEPORT, which lets a second
                // listener (another process) bind the same port silently and split the connections.
                if self.requestedPort != 0 {
                    let port = NWEndpoint.Port(rawValue: UInt16(clamping: self.requestedPort)) ?? .any
                    parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: Self.endpoint(self.bindHost), port: port)
                }
                guard let listener = try? NWListener(using: parameters) else {
                    continuation.resume(throwing: SSHError.connect("could not create the listener"))
                    return
                }
                let settled = Settled()
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.actualPort = Int(listener.port?.rawValue ?? 0)
                        if !settled.done { settled.done = true; continuation.resume() }
                    case .waiting(let error), .failed(let error):
                        // A port in use stays in `waiting` forever, so fail instead of retrying.
                        if !settled.done {
                            settled.done = true
                            self.stopOnQueue()
                            continuation.resume(throwing: SSHError.connect(self.describe(error)))
                        }
                        else { self.stopOnQueue() }
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [weak self] tcp in
                    guard let self else { return }
                    Log.debug("forward: connection accepted on port \(self.actualPort)")
                    self.queue.async {
                        // A peer that opens thousands of sockets must not exhaust file descriptors.
                        guard self.tunnels.count < 256 else { tcp.cancel(); return }
                        self.tunnels.append(tcp)
                        tcp.stateUpdateHandler = { [weak self] state in
                            switch state {
                            case .ready:
                                Log.debug("forward: client socket ready")
                                self?.tunnel(tcp, over: connection)
                            case .cancelled, .failed: self?.queue.async { self?.tunnels.removeAll { $0 === tcp } }
                            default: break
                            }
                        }
                        tcp.start(queue: self.queue)
                    }
                }
                self.listener = listener
                listener.start(queue: self.queue)
            }
        }
    }

    /// Stops listening and drops every tunnel.
    public func stop() async {
        queue.sync { stopOnQueue() }
    }

    // MARK: - Tunnels

    private func tunnel(_ tcp: NWConnection, over connection: SSHConnection) {
        let target = target
        Task.detached {
            defer { tcp.cancel() }
            do {
                let host: String, port: Int
                switch target {
                case .fixed(let fixedHost, let fixedPort): (host, port) = (fixedHost, fixedPort)
                case .socks5:
                    // A client that never finishes its handshake must not hold the tunnel: 10 s, then the
                    // socket is cancelled, which fails the pending receive.
                    let handshake = Task { try await SOCKS5.target(from: tcp) }
                    let deadline = Task {
                        do { try await Task.sleep(for: .seconds(10)) } catch { return } // cancelled: the handshake finished
                        tcp.cancel()
                    }
                    (host, port) = try await handshake.value
                    deadline.cancel()
                }
                let channel = try await connection.openDirectTCPIP(host: host, port: port)
                Log.debug("forward: channel open to \(host):\(port)")
                await pump(tcp, channel)
                await channel.close()
            } catch {
                // A failed handshake or channel open just closes the client connection.
                Log.debug("forward: tunnel ended early: \(error)")
            }
        }
    }

    // MARK: - Helpers

    private static func endpoint(_ bindHost: String) -> NWEndpoint.Host {
        switch bindHost {
        case "": .ipv4(.loopback) // an empty bind is loopback, never every interface
        case "0.0.0.0": .ipv4(.any)
        case "::": .ipv6(.any)
        default: .init(bindHost)
        }
    }

    private func describe(_ error: NWError) -> String {
        if case .posix(let code) = error, code == .EADDRINUSE { return "port \(requestedPort) is already in use" }
        return error.localizedDescription
    }

    private func stopOnQueue() {
        listener?.cancel()
        listener = nil
        tunnels.forEach { $0.cancel() }
        tunnels = []
    }
}

/// Asks the server to listen on a port and tunnels each connection it accepts to a host:port this
/// Mac can reach (what `ssh -R` does).
public final class RemoteForward: ForwardService, @unchecked Sendable {
    /// Address the server binds; empty or `0.0.0.0` listens on every interface (needs `GatewayPorts`).
    public let bindHost: String
    /// Port asked for; 0 lets the server pick.
    public let requestedPort: Int
    public let targetHost: String
    public let targetPort: Int
    /// Port the server bound once started; 0 before.
    public private(set) var actualPort = 0

    private let queue = DispatchQueue(label: "com.sshailer.forward.remote")
    private var connection: SSHConnection?
    private var listener: Transport.RemoteListener?
    private var tunnels: [NWConnection] = []

    public init(bindHost: String = "127.0.0.1", port: Int, targetHost: String, targetPort: Int) {
        self.bindHost = bindHost
        requestedPort = port
        self.targetHost = targetHost
        self.targetPort = targetPort
    }

    public func start(on connection: SSHConnection) async throws {
        let listener = try await connection.forwardListen(host: bindHost, port: requestedPort) { [weak self] channel in
            self?.queue.async { self?.tunnel(channel) }
        }
        actualPort = listener.port
        self.listener = listener
        self.connection = connection
    }

    public func stop() async {
        queue.sync {
            tunnels.forEach { $0.cancel() }
            tunnels = []
        }
        guard let connection, let listener else { return }
        self.listener = nil
        self.connection = nil
        await connection.forwardCancel(listener)
    }

    /// Relays one server-forwarded channel to the local target.
    private func tunnel(_ channel: SSHChannel) {
        let tcp = NWConnection(host: NWEndpoint.Host(targetHost), port: NWEndpoint.Port(rawValue: UInt16(clamping: targetPort))!, using: .tcp)
        tunnels.append(tcp)
        tcp.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                Log.debug("forward: remote tunnel to \(self?.targetHost ?? ""):\(self?.targetPort ?? 0)")
                Task.detached {
                    await pump(tcp, channel)
                    await channel.close()
                    tcp.cancel()
                }
            case .failed(let error):
                // Nothing to relay to: tell the server the channel is gone.
                Log.debug("forward: remote target unreachable: \(error)")
                Task.detached { await channel.close() }
            case .cancelled:
                self?.queue.async { self?.tunnels.removeAll { $0 === tcp } }
            default:
                break
            }
        }
        tcp.start(queue: queue)
    }
}

/// Copies both ways between a TCP connection and an SSH channel until both sides are done.
private func pump(_ tcp: NWConnection, _ channel: SSHChannel) async {
    await withTaskGroup(of: Void.self) { group in
        group.addTask {
            // TCP side → channel
            while true {
                do {
                    let data = try await tcp.receiveData(minimum: 1, maximum: 65536)
                    if data.isEmpty {
                        // The TCP side half-closed: the other side may still answer.
                        try? await channel.sendEOF()
                        return
                    }
                    try await channel.write(data)
                } catch {
                    // TCP side gone: close the channel so the other direction wakes up.
                    await channel.close()
                    return
                }
            }
        }
        group.addTask {
            // channel → TCP side
            while true {
                guard let data = try? await channel.read(), !data.isEmpty else { break }
                do { try await tcp.sendData(data) } catch { break }
            }
            tcp.cancel()
        }
    }
}

/// The client half of SOCKS5 as a server speaks it: no authentication, CONNECT only.
enum SOCKS5 {
    struct Mistake: Error {}

    /// Greets the client and returns the CONNECT target; throws when the client speaks anything else.
    static func target(from tcp: NWConnection) async throws -> (host: String, port: Int) {
        let head = try await receive(tcp, 2)
        let methods = try await receive(tcp, Int(head[1]))
        guard head[0] == 5, methods.contains(0) else {
            try? await send(tcp, Data([5, 0xFF]))
            throw Mistake()
        }
        try await send(tcp, Data([5, 0]))

        let request = try await receive(tcp, 4)
        guard request[0] == 5, request[1] == 1 else {
            try? await send(tcp, reply(command: 7)) // command not supported
            throw Mistake()
        }
        let host: String
        switch request[3] {
        case 1:
            host = try await receive(tcp, 4).map(String.init).joined(separator: ".")
        case 4:
            let bytes = try await receive(tcp, 16)
            host = stride(from: 0, to: 16, by: 2).map { String(format: "%x", UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1])) }
                .joined(separator: ":")
        case 3:
            let length = try await receive(tcp, 1)
            host = String(decoding: try await receive(tcp, Int(length[0])), as: UTF8.self)
        default:
            try? await send(tcp, reply(command: 8)) // address type not supported
            throw Mistake()
        }
        let portBytes = try await receive(tcp, 2)
        try await send(tcp, reply(command: 0))
        return (host, Int(portBytes[0]) << 8 | Int(portBytes[1]))
    }

    /// Success reply bound to 0.0.0.0:0 (the client ignores it).
    private static func reply(command: UInt8) -> Data {
        Data([5, command, 0, 1, 0, 0, 0, 0, 0, 0])
    }

    static func receive(_ tcp: NWConnection, _ count: Int) async throws -> Data {
        var data = Data()
        while data.count < count {
            let chunk = try await tcp.receiveData(minimum: count - data.count, maximum: count - data.count)
            if chunk.isEmpty { throw Mistake() }
            data.append(chunk)
        }
        return data
    }

    static func send(_ tcp: NWConnection, _ data: Data) async throws {
        try await tcp.sendData(data)
    }
}

/// "Already resumed" flag shared with the listener's state handler (a `@Sendable` closure).
private final class Settled: @unchecked Sendable {
    var done = false
}

extension NWConnection {
    /// The SDK has no async `receive` for connections; empty data means the peer sent EOF.
    func receiveData(minimum: Int, maximum: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            receive(minimumIncompleteLength: minimum, maximumLength: maximum) { content, _, _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: content ?? Data()) }
            }
        }
    }

    func sendData(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            send(content: data, contentContext: .defaultStream, isComplete: false,
                 completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }
}
