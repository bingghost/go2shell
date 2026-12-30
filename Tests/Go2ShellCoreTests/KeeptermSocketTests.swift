import Darwin
import Foundation
import Testing
@testable import Go2ShellCore

@Suite struct KeeptermSocketTests {
    /// A private local peer, with no Keepterm process or access to the user's sessions.
    private func withPeer(timeout: Duration = .seconds(2),
                          _ test: (KeeptermSocket, Int32) throws -> Void) throws {
        let dir = URL(fileURLWithPath: "/tmp/g2s-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("test.sock").path
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(listener >= 0)
        defer { close(listener) }
        try #require(fcntl(listener, F_SETFL, O_NONBLOCK) == 0)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0 && listen(listener, 1) == 0)
        let client = try #require(try KeeptermSocket(path: path, timeout: timeout))
        let peer = accept(listener, nil, nil)
        try #require(peer >= 0)
        defer { close(peer) }
        try #require(fcntl(peer, F_SETFL, O_NONBLOCK) == 0)
        try test(client, peer)
    }

    @Test func handlesSplitAndCoalescedLines() throws {
        try withPeer { client, peer in
            let path = "/a b/it's\n中文"
            let padding = String(repeating: "x", count: 4200)
            let replies = """
            {"event":"layout"}
            {"id":1,"ok":true,"result":{"padding":"\(padding)","protocol":1}}
            {"id":2,"ok":true,"result":{"sessionId":"s_new"}}

            """
            let sent = Array(replies.utf8).withUnsafeBytes { send(peer, $0.baseAddress, $0.count, 0) }
            try #require(sent == replies.utf8.count)
            #expect(try client.request("hello", ["protocol": 1]).protocol == 1)
            #expect(try client.request("session.spawn", ["cwd": path]).sessionId == "s_new")

            var buffer = [UInt8](repeating: 0, count: 1024)
            var requests = Data()
            while requests.count(where: { $0 == 0x0A }) < 2 {
                let size = recv(peer, &buffer, buffer.count, 0)
                try #require(size > 0)
                requests.append(contentsOf: buffer.prefix(size))
            }
            let lines = requests.split(separator: 0x0A)
            try #require(lines.count == 2)
            let request = try #require(try JSONSerialization.jsonObject(with: Data(lines[1])) as? [String: Any])
            #expect(request["id"] as? Int == 2)
            #expect(request["op"] as? String == "session.spawn")
            #expect(request["params"] as? [String: String] == ["cwd": path])
        }
    }

    @Test func connectionLimitIsReportedAsUnavailable() throws {
        try withPeer { client, peer in
            let line = #"{"id":null,"ok":false,"error":{"code":"internal","message":"busy"}}"#
            let bytes = Array((line + "\n").utf8)
            try #require(bytes.withUnsafeBytes { send(peer, $0.baseAddress, $0.count, 0) } == bytes.count)
            #expect(throws: Go2ShellError.keepterm(.unavailable)) { try client.request("hello", [:]) }
        }
    }

    @Test(arguments: ["bad json", #"{"id":2,"ok":true,"result":{}}"#, #"{"id":1,"ok":true}"#])
    func rejectsInvalidReply(_ line: String) throws {
        try withPeer { client, peer in
            let bytes = Array((line + "\n").utf8)
            try #require(bytes.withUnsafeBytes { send(peer, $0.baseAddress, $0.count, 0) } == bytes.count)
            #expect(throws: Go2ShellError.keepterm(.incompatible)) { try client.request("hello", [:]) }
        }
    }

    @Test func unresponsivePeerTimesOut() throws {
        try withPeer(timeout: .milliseconds(50)) { client, _ in
            #expect(throws: Go2ShellError.keepterm(.unavailable)) { try client.request("hello", [:]) }
        }
    }

    @Test func longSocketPathsAreNeverTruncated() {
        #expect(throws: Go2ShellError.keepterm(.unavailable)) {
            try KeeptermSocket(path: "/" + String(repeating: "文", count: 35))
        }
    }
}
