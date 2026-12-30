import Foundation
import Testing
@testable import Go2ShellCore

@Suite struct KeeptermClientTests {
    private final class Service {
        var operations: [String] = []
        var params: [String: [String: Any]] = [:]
        var failure: (operation: String, error: Error)?
        var replies: [String: KeeptermSocket.Result] = [
            "hello": .init(protocol: 1),
            "session.spawn": .init(sessionId: "s_new"),
            "layout.openTab": .init(windows: 1),
            "session.write": .init(outcome: "written"),
            "layout.reveal": .init(windows: 1),
            "session.kill": .init(),
        ]

        func request(_ op: String, _ arguments: [String: Any]) throws -> KeeptermSocket.Result {
            operations.append(op)
            params[op] = arguments
            if let failure, failure.operation == op { throw failure.error }
            return try #require(replies[op])
        }

        @discardableResult
        func open(_ path: String = "/tmp", template: String = CommandTemplate.defaultTemplate) throws -> KeeptermClient.Tab {
            try KeeptermClient.openTab(directory: path, command: CommandTemplate(template).render(path: path),
                                       request: request)
        }
    }

    @Test func opensAndRevealsOnlyTheNewSession() throws {
        let service = Service()
        let path = "/Users/me/it's 中文 $(echo no)"
        let tab = try service.open(path)
        #expect(!tab.needsWindow)
        #expect(tab.commandWritten)
        #expect(service.operations == ["hello", "session.spawn", "layout.openTab", "session.write", "layout.reveal"])
        #expect(service.params["hello"]?["protocol"] as? Int == 1)
        #expect(service.params["hello"]?["client"] as? [String: String] == ["name": "Go2Shell", "kind": "program"])
        #expect(service.params["session.spawn"]?["cwd"] as? String == path)
        #expect(service.params["session.spawn"]?["command"] == nil)
        #expect(service.params["layout.openTab"]?["root"] as? [String: String] == ["type": "pane", "sessionId": "s_new"])
        #expect(service.params["layout.openTab"]?["select"] as? Bool == true)
        let write = try #require(service.params["session.write"])
        #expect(write["sessionId"] as? String == "s_new")
        #expect(write["data"] as? String == "cd '/Users/me/it'\\''s 中文 $(echo no)'; clear; pwd\n")
        #expect(UUID(uuidString: write["requestId"] as? String ?? "") != nil)
        #expect(service.params["layout.reveal"]?["sessionId"] as? String == "s_new")
    }

    @Test func avoidsControlKeystrokesAndLongInput() throws {
        for path in ["/a b/it's\n中文 🚀", "/tab\tand\u{1B}escape", "/" + String(repeating: "文", count: 340)] {
            try checkIndirectInput(path)
        }
    }

    private func checkIndirectInput(_ path: String) throws {
        let service = Service()
        let template = "cd %PATH% && ls"
        try service.open(path, template: template)
        #expect(service.params["session.spawn"]?["cwd"] as? String == path)
        let env = try #require(service.params["session.spawn"]?["env"] as? [String: String])
        #expect(env["GO2SHELL_COMMAND"] == CommandTemplate(template).render(path: path))
        #expect(service.params["session.write"]?["data"] as? String == "eval \"$GO2SHELL_COMMAND\"; unset GO2SHELL_COMMAND\n")
    }

    @Test func serviceWithNoWindowNeedsActivation() throws {
        let service = Service()
        service.replies["layout.openTab"] = .init(windows: 0)
        #expect(try service.open().needsWindow)
        #expect(service.operations == ["hello", "session.spawn", "layout.openTab", "session.write"])
    }

    @Test func windowClosedDuringLaunch() throws {
        let service = Service()
        service.replies["layout.reveal"] = .init(windows: 0)
        #expect(try service.open().needsWindow)
    }

    @Test func incompatibleServiceStopsBeforeSpawn() {
        let service = Service()
        service.replies["hello"] = .init(protocol: 2)
        #expect(throws: Go2ShellError.keepterm(.incompatible)) { try service.open() }
        #expect(service.operations == ["hello"])
    }

    @Test func missingSessionIDStopsBeforeWrite() {
        let service = Service()
        service.replies["session.spawn"] = .init(sessionId: "")
        #expect(throws: Go2ShellError.keepterm(.incompatible)) { try service.open() }
        #expect(service.operations == ["hello", "session.spawn"])
    }

    @Test(arguments: ["unknown_op", "bad_layout", "bad_request"])
    func rejectedTabReleasesOnlyTheNewSession(_ code: String) {
        let service = Service()
        service.failure = ("layout.openTab", KeeptermSocket.Rejection(code: code))
        #expect(throws: KeeptermSocket.Rejection.self) { try service.open() }
        #expect(service.operations == ["hello", "session.spawn", "layout.openTab", "session.kill"])
        #expect(service.params["session.kill"]?["sessionId"] as? String == "s_new")
    }

    @Test(arguments: ["already_shown", "internal", "server_stopping"])
    func ambiguousTabFailureLeavesSessionAlone(_ code: String) {
        let service = Service()
        service.failure = ("layout.openTab", KeeptermSocket.Rejection(code: code))
        #expect(throws: KeeptermSocket.Rejection.self) { try service.open() }
        #expect(service.operations == ["hello", "session.spawn", "layout.openTab"])
    }

    @Test func lostReplyDoesNotKillPotentiallyVisibleSession() {
        let service = Service()
        service.failure = ("layout.openTab", Go2ShellError.keepterm(.unavailable))
        #expect(throws: Go2ShellError.keepterm(.unavailable)) { try service.open() }
        #expect(service.operations == ["hello", "session.spawn", "layout.openTab"])
    }

    @Test func missingTabConfirmationStopsBeforeWrite() {
        let service = Service()
        service.replies["layout.openTab"] = .init()
        #expect(throws: Go2ShellError.keepterm(.incompatible)) { try service.open() }
        #expect(service.operations == ["hello", "session.spawn", "layout.openTab"])
    }

    @Test func olderServiceWithoutRevealNeedsAppActivation() throws {
        let service = Service()
        service.failure = ("layout.reveal", KeeptermSocket.Rejection(code: "unknown_op"))
        let tab = try service.open()
        #expect(tab.needsWindow)
        #expect(tab.commandWritten)
        #expect(service.operations == ["hello", "session.spawn", "layout.openTab", "session.write", "layout.reveal"])
    }

    @Test(arguments: ["not_written", "session_gone", "unknown"])
    func failedWriteDoesNotRepeatOrKill(_ outcome: String) throws {
        let service = Service()
        service.replies["session.write"] = .init(outcome: outcome)
        let tab = try service.open()
        #expect(!tab.commandWritten)
        #expect(!tab.needsWindow)
        #expect(service.operations == ["hello", "session.spawn", "layout.openTab", "session.write", "layout.reveal"])
    }

    @Test func customHomeDoesNotLaunchTheDefaultApp() async {
        let client = KeeptermClient(home: "/tmp/\(UUID().uuidString)")
        await #expect(throws: Go2ShellError.keepterm(.unavailable)) {
            try await client.openTab(directory: "/tmp", command: "pwd") {
                Issue.record("Unexpected system app launch")
            }
        }
    }

    @Test func missingDefaultServiceAsksTheAppToStart() async {
        struct LaunchRequested: Error {}
        let home = URL(fileURLWithPath: "/tmp/\(UUID().uuidString)", isDirectory: true)
        let client = KeeptermClient(home: nil, userHome: home)
        #expect(client.socketPath == home.path + "/Library/Application Support/Keepterm/run/keepterm.sock")
        await #expect(throws: LaunchRequested.self) {
            try await client.openTab(directory: "/tmp", command: "pwd") { throw LaunchRequested() }
        }
    }
}
