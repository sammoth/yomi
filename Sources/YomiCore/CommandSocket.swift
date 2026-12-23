import Foundation

/// The connection between the `yomi` command and the app: a Unix socket in the
/// user's own folder. One request and its reply, as JSON, for each connection.
public enum CommandSocket {
    public enum Failure: Error {
        case notRunning
        case refused(String)
    }

    /// `YOMI_SOCKET` puts it elsewhere, for tests.
    public static var path: String {
        if let path = ProcessInfo.processInfo.environment["YOMI_SOCKET"], !path.isEmpty { return path }
        return NSHomeDirectory() + "/Library/Application Support/Yomi/yomi.sock"
    }

    /// Asks the app, and waits for the answer. Blocking.
    public static func send(_ request: CommandRequest, to path: String = path, timeout: TimeInterval = 60) throws -> CommandReply {
        let socket = try connect(to: path)
        defer { close(socket) }
        setTimeout(timeout, on: socket)
        guard write(try JSONEncoder().encode(request), to: socket) else { throw Failure.refused("Yomi closed the connection.") }
        shutdown(socket, SHUT_WR)
        guard let data = read(from: socket) else { throw Failure.refused("Yomi didn\u{2019}t answer.") }
        guard let reply = try? JSONDecoder().decode(CommandReply.self, from: data) else {
            throw Failure.refused("Yomi gave no answer that this command understands.")
        }
        return reply
    }

    static func connect(to path: String) throws -> Int32 {
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw Failure.refused(String(cString: strerror(errno))) }
        noSignal(on: socket)
        guard try withAddress(path, { Darwin.connect(socket, $0, $1) }) == 0 else {
            let error = errno
            close(socket)
            // Nobody has it, or whoever did is gone.
            if error == ENOENT || error == ECONNREFUSED { throw Failure.notRunning }
            throw Failure.refused("Can\u{2019}t connect to Yomi: \(String(cString: strerror(error))).")
        }
        return socket
    }

    // MARK: Bytes

    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.refused("The path of the socket is too long: \(path)") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// The other end closing early is an error to handle, not one to die of.
    static func noSignal(on socket: Int32) {
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    static func setTimeout(_ seconds: TimeInterval, on socket: Int32) {
        var time = timeval(tv_sec: Int(seconds), tv_usec: 0)
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] { setsockopt(socket, SOL_SOCKET, option, &time, socklen_t(MemoryLayout<timeval>.size)) }
    }

    static func write(_ data: Data, to socket: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var done = 0
            while done < bytes.count {
                let count = Darwin.write(socket, bytes.baseAddress! + done, bytes.count - done)
                if count < 0, errno == EINTR { continue }
                if count <= 0 { return false }
                done += count
            }
            return true
        }
    }

    /// All there is until the other end is done; nil if that takes too long or
    /// it's far too much.
    static func read(from socket: Int32, limit: Int = 64 << 20) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let count = Darwin.read(socket, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            if count < 0 { return nil }
            if count == 0 { return data }
            data.append(contentsOf: buffer[..<count])
            if data.count > limit { return nil }
        }
    }
}

/// The app's end.
public final class CommandListener: @unchecked Sendable {
    public typealias Handler = @Sendable (CommandRequest, @escaping @Sendable (CommandReply) -> Void) -> Void

    private let path: String
    private let source: DispatchSourceRead
    private let work = DispatchQueue(label: "yomi.commands", qos: .userInitiated, attributes: .concurrent)

    /// Nil if another Yomi is listening already, or it can't be done.
    public init?(path: String = CommandSocket.path, handler: @escaping Handler) {
        self.path = path
        if let other = try? CommandSocket.connect(to: path) {
            close(other)
            return nil
        }
        // Only for this user, from the moment it's there.
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Left by one that didn't quit properly. Nothing else is removed.
        var status = stat()
        if lstat(path, &status) == 0 {
            guard status.st_mode & S_IFMT == S_IFSOCK else { return nil }
            unlink(path)
        }
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { return nil }
        let mask = umask(0o177)
        let isBound = (try? CommandSocket.withAddress(path) { bind(socket, $0, $1) }) == 0
        umask(mask)
        guard isBound, listen(socket, 16) == 0 else {
            close(socket)
            return nil
        }
        _ = fcntl(socket, F_SETFD, FD_CLOEXEC)
        source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: work)
        source.setEventHandler { [work] in
            let client = accept(socket, nil, nil)
            guard client >= 0 else { return }
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            work.async { Self.serve(client, handler) }
        }
        source.setCancelHandler { close(socket) }
        source.resume()
    }

    private static func serve(_ client: Int32, _ handler: Handler) {
        CommandSocket.noSignal(on: client)
        CommandSocket.setTimeout(10, on: client)
        var user: uid_t = 0, group: gid_t = 0
        guard getpeereid(client, &user, &group) == 0, user == getuid(), let data = CommandSocket.read(from: client) else { return void(close(client)) }
        let reply: @Sendable (CommandReply) -> Void = { reply in
            if let data = try? JSONEncoder().encode(reply) { _ = CommandSocket.write(data, to: client) }
            close(client)
        }
        // Only asking whether anyone is there.
        if data.isEmpty { return void(close(client)) }
        guard let request = try? JSONDecoder().decode(CommandRequest.self, from: data) else {
            return reply(.init(problem: "The Yomi that\u{2019}s running doesn\u{2019}t know this command. Quit it and open it again."))
        }
        handler(request, reply)
    }

    private static func void(_: Int32) {}

    public func stop() {
        guard !source.isCancelled else { return }
        source.cancel()
        unlink(path)
    }
}
