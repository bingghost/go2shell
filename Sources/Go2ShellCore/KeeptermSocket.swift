import Darwin
import Foundation

/// One short-lived connection to Keepterm. Only one request is in flight at a time.
final class KeeptermSocket {
    struct Result: Decodable {
        var `protocol`: Int?
        var sessionId: String?
        var windows: Int?
        var outcome: String?
    }

    /// The message may contain a private path. Only decode the machine-readable code.
    struct Rejection: Decodable, Error {
        let code: String
    }

    private struct Reply: Decodable {
        let id: Int?
        let event: String?
        let ok: Bool?
        let result: Result?
        let error: Rejection?
    }

    private let fd: Int32
    private var nextID = 1
    private var input = Data()
    private let deadline: ContinuousClock.Instant
    private static let maxLineBytes = 2 * 1024 * 1024

    /// Only a missing socket or a refused connection is safe to retry during a cold start.
    init?(path: String, timeout: Duration = .seconds(5)) throws {
        var address = sockaddr_un()
        let bytes = path.utf8
        guard !bytes.contains(0), bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw Go2ShellError.keepterm(.unavailable)
        }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }

        deadline = .now + timeout
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var enabled: Int32 = 1
        guard fd >= 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled))) == 0
        else { throw Go2ShellError.keepterm(.unavailable) }

        let status = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if status < 0 {
            if errno == ENOENT || errno == ECONNREFUSED { return nil }
            guard errno == EINPROGRESS else { throw Go2ShellError.keepterm(.unavailable) }
            try wait(for: POLLOUT)
        }
        // Never give a directory or command to a service running as another user.
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else {
            throw Go2ShellError.keepterm(.unavailable)
        }
    }

    deinit { if fd >= 0 { close(fd) } }

    func request(_ operation: String, _ params: [String: Any]) throws -> Result {
        let id = nextID
        nextID += 1
        var line = try JSONSerialization.data(withJSONObject: ["id": id, "op": operation, "params": params])
        guard line.count <= Self.maxLineBytes else { throw Go2ShellError.keepterm(.sessionFailed) }
        line.append(0x0A)
        try line.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                try wait(for: POLLOUT)
                let count = send(fd, bytes.baseAddress! + offset, bytes.count - offset, 0)
                if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard count > 0 else { throw Go2ShellError.keepterm(.unavailable) }
                offset += count
            }
        }

        while true {
            let data = try readLine()
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
                throw Go2ShellError.keepterm(.incompatible)
            }
            if reply.id == nil, reply.event != nil { continue }
            // Keepterm refuses excess connections before reading the first request.
            if reply.id == nil, reply.ok == false, reply.error?.code == "internal" {
                throw Go2ShellError.keepterm(.unavailable)
            }
            guard reply.id == id else { throw Go2ShellError.keepterm(.incompatible) }
            if reply.ok == false, let error = reply.error { throw error }
            guard reply.ok == true, let result = reply.result else {
                throw Go2ShellError.keepterm(.incompatible)
            }
            return result
        }
    }

    private func readLine() throws -> Data {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var start = input.startIndex
        while true {
            if let end = input[start...].firstIndex(of: 0x0A) {
                let line = input[..<end]
                guard line.count <= Self.maxLineBytes else { throw Go2ShellError.keepterm(.incompatible) }
                input.removeSubrange(...end)
                return line
            }
            guard input.count <= Self.maxLineBytes else { throw Go2ShellError.keepterm(.incompatible) }
            try wait(for: POLLIN)
            let count = recv(fd, &buffer, buffer.count, 0)
            if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard count > 0 else { throw Go2ShellError.keepterm(.unavailable) }
            start = input.endIndex
            input.append(contentsOf: buffer.prefix(count))
        }
    }

    /// One deadline for the whole exchange, even if the peer sends only partial lines.
    private func wait(for events: Int32) throws {
        var descriptor = pollfd(fd: fd, events: Int16(events), revents: 0)
        while ContinuousClock.now < deadline {
            let left = (deadline - .now).components
            let ms = left.seconds * 1000 + left.attoseconds / 1_000_000_000_000_000
            let ready = poll(&descriptor, 1, Int32(max(1, ms)))
            if ready < 0 && errno == EINTR { continue }
            if ready > 0 && descriptor.revents & descriptor.events != 0 { return }
            break
        }
        throw Go2ShellError.keepterm(.unavailable)
    }
}
