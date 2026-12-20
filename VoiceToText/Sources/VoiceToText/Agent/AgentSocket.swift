import Foundation

/// A Unix domain socket that only this Mac user can open. The app listens;
/// the CLI connects, sends one JSON line, and reads one JSON line back.
///   ~/Library/Application Support/voice-to-text/agent.sock   the real app
///   <APP_STORE>.sock                                         a test run
///   APP_AGENT_SOCKET=<path>                                  any other place
nonisolated enum AgentSocket {
    static var path: String {
        let env = ProcessInfo.processInfo.environment
        if let path = env["APP_AGENT_SOCKET"], !path.isEmpty { return path }
        if let store = env["APP_STORE"], !store.isEmpty { return store + ".sock" }
        return URL.applicationSupportDirectory.appending(path: "voice-to-text/agent.sock").path
    }

    /// Runs `body` with the socket's address (paths over 103 bytes don't fit).
    private static func withAddress<T>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw AgentError.invalid("socket path is too long: \(path). Set APP_AGENT_SOCKET to a shorter path")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes + [0]) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// Starts listening. `handle` runs on the main actor for each request.
    /// False when another copy of the app already owns this socket.
    @discardableResult
    static func listen(handle: @escaping @MainActor @Sendable (Data) async -> Data) -> Bool {
        // One copy at a time, even when two start at once. The kernel drops the lock when the app quits or crashes.
        let lock = open(path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if lock >= 0, flock(lock, LOCK_EX | LOCK_NB) != 0 { close(lock); return false }
        unlink(path)
        let server = socket(AF_UNIX, SOCK_STREAM, 0)
        guard server >= 0, (try? withAddress({ bind(server, $0, $1) })) == 0, Darwin.listen(server, 16) == 0 else {
            print("AGENT could not listen on \(path): \(String(cString: strerror(errno)))")
            return true
        }
        chmod(path, 0o600)
        Thread.detachNewThread {
            while true {
                let client = accept(server, nil, nil)
                guard client >= 0 else { Thread.sleep(forTimeInterval: 0.1); continue }
                Thread.detachNewThread { serve(client, handle: handle) }
            }
        }
        return true
    }

    private static func serve(_ client: Int32, handle: @escaping @MainActor @Sendable (Data) async -> Data) {
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let request = readLine(client)
        // Commands are async (the mic, the model). This thread serves one client, so it may wait; the main thread may not.
        let reply = Reply()
        let done = DispatchSemaphore(value: 0)
        Task { @MainActor in
            reply.data = await handle(request)
            done.signal()
        }
        done.wait()
        write(client, reply.data + Data("\n".utf8))
        close(client)
    }

    /// Sends one request to the running app and returns the reply.
    static func send(_ request: Data) throws -> Data {
        let client = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(client) }
        guard client >= 0, try withAddress({ connect(client, $0, $1) }) == 0 else {
            throw AgentError.unavailable("VoiceToText is not running. Open it first")
        }
        write(client, request + Data("\n".utf8))
        // `stop` may wait for the model's first download.
        var timeout = timeval(tv_sec: 900, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return readLine(client)
    }

    private static func readLine(_ socket: Int32) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(socket, &buffer, buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
            if buffer[count - 1] == UInt8(ascii: "\n") { break }
        }
        return data
    }

    private static func write(_ socket: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let sent = Darwin.write(socket, raw.baseAddress! + offset, raw.count - offset)
                if sent <= 0 { return }
                offset += sent
            }
        }
    }
}

/// The reply, handed from the main actor to the serving thread.
private nonisolated final class Reply: @unchecked Sendable {
    var data = Data()
}
