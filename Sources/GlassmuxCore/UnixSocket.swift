import Foundation

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

/// Listens on a Unix socket and answers newline-delimited JSON requests.
/// Each connection is served on its own thread, so a slow client can't
/// stall the others; `handler` decides which thread does the real work (the
/// app hops to the main thread there).
public final class SocketServer: @unchecked Sendable {
    public typealias Handler = @Sendable (Request) -> Response

    public let path: URL
    private let handler: Handler
    private var listenFD: Int32 = -1
    private var source: (any DispatchSourceRead)?
    private let queue = DispatchQueue(label: "glassmux.socket.accept")

    public init(path: URL, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    /// Bind and start accepting. Fails if another glassmux is already
    /// listening there; a stale socket file left by a crash is replaced.
    public func start() throws {
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: path.path) {
            if (try? SocketClient.send(Request(.ping), to: path, timeout: 1)) != nil {
                throw GlassmuxError("another glassmux is already listening on \(path.path); quit it first")
            }
            unlink(path.path)
        }
        let fd = socket(AF_UNIX, streamSocketType, 0)
        guard fd >= 0 else { throw GlassmuxError("could not create a socket: \(errnoString())") }
        var addr = try sockaddrUnix(path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            let message = errnoString()
            close(fd)
            throw GlassmuxError("could not listen on \(path.path): \(message)")
        }
        // Only this user may talk to the app.
        chmod(path.path, 0o600)
        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptOne() }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    public func stop() {
        source?.cancel()
        source = nil
        if listenFD >= 0 {
            unlink(path.path)
            listenFD = -1
        }
    }

    deinit { stop() }

    private func acceptOne() {
        let client = accept(listenFD, nil, nil)
        guard client >= 0 else { return }
        noSigPipe(client)
        setTimeout(client, seconds: 10)
        let handler = handler
        Thread.detachNewThread {
            defer { close(client) }
            var reader = LineReader(fd: client)
            while let line = reader.next() {
                let response: Response
                switch LineCodec.decodeRequest(line) {
                case let .success(request): response = handler(request)
                case let .failure(error): response = .failure(error.message)
                }
                guard let data = try? LineCodec.encode(response), writeAll(client, data) else { return }
            }
        }
    }
}

/// One-shot client: send a request, wait for its response.
public enum SocketClient {
    /// Why `connect` failed, said so the reader (often an agent) does the
    /// right thing. A sandbox that blocks the socket (Codex's, by default)
    /// fails with EPERM: saying "isn't running" there sent agents looking
    /// for a problem that wasn't there.
    static func connectError(_ code: Int32, path: URL) -> GlassmuxError {
        switch code {
        case ENOENT, ECONNREFUSED:
            return GlassmuxError("glassmux isn't running (nothing listening on \(path.path)); start the app first")
        case EPERM, EACCES:
            return GlassmuxError(
                "can't reach glassmux at \(path.path): permission denied. If this runs inside an agent's "
                    + "sandbox, run it outside the sandbox or allow the sandbox to use this socket")
        default:
            return GlassmuxError("can't reach glassmux at \(path.path): \(String(cString: strerror(code)))")
        }
    }

    public static func send(_ request: Request, to path: URL, timeout: TimeInterval = 5) throws -> Response {
        let fd = socket(AF_UNIX, streamSocketType, 0)
        guard fd >= 0 else { throw GlassmuxError("could not create a socket: \(errnoString())") }
        defer { close(fd) }
        noSigPipe(fd)
        setTimeout(fd, seconds: timeout)
        var addr = try sockaddrUnix(path)
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw connectError(errno, path: path) }
        guard writeAll(fd, try LineCodec.encode(request)) else {
            throw GlassmuxError("could not send to glassmux: \(errnoString())")
        }
        var reader = LineReader(fd: fd)
        guard let line = reader.next() else {
            throw GlassmuxError("glassmux closed the connection without answering")
        }
        return try LineCodec.decodeResponse(line)
    }
}

// MARK: - POSIX helpers

#if canImport(Darwin)
    private let streamSocketType = SOCK_STREAM
    // Darwin turns SIGPIPE off per socket (`noSigPipe`).
    private let sendFlags: Int32 = 0
#else
    private let streamSocketType = Int32(SOCK_STREAM.rawValue)
    // Linux has no SO_NOSIGPIPE; each send asks for no SIGPIPE instead, so a
    // client that hangs up can't kill the app.
    private let sendFlags = Int32(MSG_NOSIGNAL)
#endif

/// Reads newline-terminated lines from a blocking socket.
struct LineReader {
    let fd: Int32
    private var buffer = Data()

    init(fd: Int32) { self.fd = fd }

    mutating func next() -> Data? {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                return Data(line)
            }
            // Cap a single message at 8 MiB so a broken client can't eat memory.
            guard buffer.count < 8 << 20 else { return nil }
            let n = read(fd, &chunk, chunk.count)
            guard n > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
}

private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            let n = send(fd, raw.baseAddress! + offset, raw.count - offset, sendFlags)
            if n <= 0 { return false }
            offset += n
        }
        return true
    }
}

private func sockaddrUnix(_ path: URL) throws -> sockaddr_un {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.path.utf8)
    let capacity = MemoryLayout.size(ofValue: addr.sun_path)
    guard bytes.count < capacity else {
        throw GlassmuxError(
            "socket path \(path.path) is too long (max \(capacity - 1) bytes); set GLASSMUX_SOCKET to a shorter path")
    }
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        buf.copyBytes(from: bytes)
        buf[bytes.count] = 0
    }
    return addr
}

private func noSigPipe(_ fd: Int32) {
    #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    #endif
}

private func setTimeout(_ fd: Int32, seconds: TimeInterval) {
    var tv = timeval(tv_sec: .init(seconds), tv_usec: .init((seconds - floor(seconds)) * 1_000_000))
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
}

private func errnoString() -> String {
    String(cString: strerror(errno))
}
