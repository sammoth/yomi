import Foundation

/// A minimal msgpack-RPC client for Neovim's `--listen` socket.
///
/// One connection stays open, so each request is a message round trip
/// (about a millisecond) instead of starting an `nvim --server` process,
/// which takes ~90 ms when started from the app. Only `nvim_eval` is used;
/// results come back as strings.
///
/// Not thread-safe: use from one serial queue.
final class NeovimRPC: @unchecked Sendable {
    let socketPath: String
    private var fd: Int32 = -1
    private var nextID: UInt32 = 1
    private var buffer = Data()
    /// The other end hung up, rather than not answering.
    private var isClosed = false

    init(socketPath: String) {
        self.socketPath = socketPath
    }

    deinit { close() }

    var isConnected: Bool { fd >= 0 }

    func close() {
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
        buffer.removeAll()
    }

    enum Answer {
        case value(String)
        /// Neovim said no. Asking again would only do it twice.
        case error
        /// It was asked, but didn't say anything in time: it may still do it.
        case none
        case notConnected
    }

    /// Evaluates a Vimscript expression.
    func eval(_ expression: String) -> Answer {
        if fd < 0, !connect() { return .notConnected }
        let answer = request(expression)
        switch answer {
        case .value, .error: return answer
        case .none:
            close()
            return answer
        case .notConnected:
            // The socket may have gone stale (Neovim restarted): reconnect once.
            close()
            return connect() ? request(expression) : .notConnected
        }
    }

    // MARK: Connection

    private func connect() -> Bool {
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { return false }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(socketPath.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { Darwin.close(socket); return false }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: path)
            raw[path.count] = 0
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { Darwin.close(socket); return false }
        // Don't wait forever on a wedged Neovim.
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        fd = socket
        return true
    }

    private func request(_ expression: String) -> Answer {
        let id = nextID
        nextID &+= 1
        // [type 0 = request, msgid, method, params]
        var message = Data()
        Pack.array(4, into: &message)
        Pack.uint(0, into: &message)
        Pack.uint(UInt64(id), into: &message)
        Pack.string("nvim_eval", into: &message)
        Pack.array(1, into: &message)
        Pack.string(expression, into: &message)
        guard write(message) else { return .notConnected }

        // Read until our response arrives; skip notifications.
        while true {
            guard let value = readMessage() else { return isClosed ? .notConnected : .none }
            guard case .array(let parts) = value, parts.count >= 3, case .int(let type) = parts[0] else { return .none }
            guard type == 1, parts.count == 4, case .int(let msgID) = parts[1], msgID == Int64(id) else { continue }
            if case .nil = parts[2] { return .value(parts[3].text ?? "") }
            return .error
        }
    }

    private func write(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }

    /// Reads one complete msgpack value from the socket.
    private func readMessage() -> Unpack.Value? {
        while true {
            if !buffer.isEmpty {
                var cursor = 0
                if let value = try? Unpack.value(buffer, &cursor) {
                    buffer.removeFirst(cursor)
                    return value
                }
            }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let count = read(fd, &chunk, chunk.count)
            if count <= 0 {
                isClosed = count == 0
                return nil
            }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }

    // MARK: msgpack

    enum Pack {
        static func array(_ count: Int, into data: inout Data) {
            if count < 16 { data.append(UInt8(0x90 | count)) }
            else { data.append(0xdc); append(UInt16(count), &data) }
        }

        static func uint(_ value: UInt64, into data: inout Data) {
            if value < 128 { data.append(UInt8(value)) }
            else if value <= UInt64(UInt8.max) { data.append(0xcc); data.append(UInt8(value)) }
            else if value <= UInt64(UInt16.max) { data.append(0xcd); append(UInt16(value), &data) }
            else if value <= UInt64(UInt32.max) { data.append(0xce); append(UInt32(value), &data) }
            else { data.append(0xcf); append(value, &data) }
        }

        static func string(_ value: String, into data: inout Data) {
            let bytes = Array(value.utf8)
            if bytes.count < 32 { data.append(UInt8(0xa0 | bytes.count)) }
            else if bytes.count <= Int(UInt8.max) { data.append(0xd9); data.append(UInt8(bytes.count)) }
            else if bytes.count <= Int(UInt16.max) { data.append(0xda); append(UInt16(bytes.count), &data) }
            else { data.append(0xdb); append(UInt32(bytes.count), &data) }
            data.append(contentsOf: bytes)
        }

        private static func append<T: FixedWidthInteger>(_ value: T, _ data: inout Data) {
            withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        }
    }

    enum Unpack {
        indirect enum Value {
            case `nil`, bool(Bool), int(Int64), double(Double), string(String), binary(Data)
            case array([Value]), map([(Value, Value)]), ext(Int8, Data)

            /// Results as text: strings as they are, numbers in decimal.
            var text: String? {
                switch self {
                case .string(let s): s
                case .int(let i): String(i)
                case .double(let d): String(d)
                case .bool(let b): b ? "1" : "0"
                case .nil: ""
                default: nil
                }
            }
        }

        struct Incomplete: Error {}

        static func value(_ data: Data, _ i: inout Int) throws -> Value {
            let start = data.startIndex
            func byte() throws -> UInt8 {
                guard start + i < data.endIndex else { throw Incomplete() }
                defer { i += 1 }
                return data[start + i]
            }
            func bytes(_ n: Int) throws -> Data {
                guard start + i + n <= data.endIndex else { throw Incomplete() }
                defer { i += n }
                return data.subdata(in: (start + i)..<(start + i + n))
            }
            func uint(_ n: Int) throws -> UInt64 {
                try bytes(n).reduce(0) { $0 << 8 | UInt64($1) }
            }
            func int(_ n: Int) throws -> Int64 {
                let raw = try uint(n)
                let shift = UInt64(64 - n * 8)
                return Int64(bitPattern: raw << shift) >> Int64(shift)
            }
            func array(_ n: Int) throws -> Value { .array(try (0..<n).map { _ in try value(data, &i) }) }
            func map(_ n: Int) throws -> Value { .map(try (0..<n).map { _ in (try value(data, &i), try value(data, &i)) }) }
            func string(_ n: Int) throws -> Value { .string(String(decoding: try bytes(n), as: UTF8.self)) }
            func ext(_ n: Int) throws -> Value { let type = Int8(bitPattern: try byte()); return .ext(type, try bytes(n)) }

            let b = try byte()
            switch b {
            case 0x00...0x7f: return .int(Int64(b))
            case 0x80...0x8f: return try map(Int(b & 0x0f))
            case 0x90...0x9f: return try array(Int(b & 0x0f))
            case 0xa0...0xbf: return try string(Int(b & 0x1f))
            case 0xc0: return .nil
            case 0xc2: return .bool(false)
            case 0xc3: return .bool(true)
            case 0xc4: return .binary(try bytes(Int(try uint(1))))
            case 0xc5: return .binary(try bytes(Int(try uint(2))))
            case 0xc6: return .binary(try bytes(Int(try uint(4))))
            case 0xc7: return try ext(Int(try uint(1)))
            case 0xc8: return try ext(Int(try uint(2)))
            case 0xc9: return try ext(Int(try uint(4)))
            case 0xca: return .double(Double(Float(bitPattern: UInt32(try uint(4)))))
            case 0xcb: return .double(Double(bitPattern: try uint(8)))
            case 0xcc: return .int(Int64(try uint(1)))
            case 0xcd: return .int(Int64(try uint(2)))
            case 0xce: return .int(Int64(try uint(4)))
            case 0xcf: return .int(Int64(bitPattern: try uint(8)))
            case 0xd0: return .int(try int(1))
            case 0xd1: return .int(try int(2))
            case 0xd2: return .int(try int(4))
            case 0xd3: return .int(try int(8))
            case 0xd4: return try ext(1)
            case 0xd5: return try ext(2)
            case 0xd6: return try ext(4)
            case 0xd7: return try ext(8)
            case 0xd8: return try ext(16)
            case 0xd9: return try string(Int(try uint(1)))
            case 0xda: return try string(Int(try uint(2)))
            case 0xdb: return try string(Int(try uint(4)))
            case 0xdc: return try array(Int(try uint(2)))
            case 0xdd: return try array(Int(try uint(4)))
            case 0xde: return try map(Int(try uint(2)))
            case 0xdf: return try map(Int(try uint(4)))
            default: return .int(Int64(Int8(bitPattern: b)))  // negative fixint 0xe0...0xff
            }
        }
    }
}
