import Foundation

/// Keepterm protocol 1. The service owns sessions independently of the app window.
package struct KeeptermClient: Sendable {
    let socketPath: String
    private let customHome: Bool

    package init(home: String? = ProcessInfo.processInfo.environment["KEEPTERM_HOME"],
                 userHome: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let root: URL
        if let home, !home.isEmpty {
            root = URL(fileURLWithPath: home, isDirectory: true)
            customHome = true
        } else {
            root = userHome.appendingPathComponent("Library/Application Support/Keepterm", isDirectory: true)
            customHome = false
        }
        socketPath = root.appendingPathComponent("run/keepterm.sock").path
    }

    package func openTab(directory: String, command: String,
                         showApplication: @MainActor @Sendable () async throws -> Void) async throws {
        var startedApp = false
        let deadline = ContinuousClock.now + .seconds(10)
        while true {
            try Task.checkCancellation()
            if let tab = try await tryOpen(directory: directory, command: command) {
                if tab.needsWindow && !startedApp && !customHome {
                    do { try await showApplication() }
                    catch { throw Go2ShellError.keepterm(.windowFailed) }
                }
                guard tab.commandWritten else { throw Go2ShellError.keepterm(.commandFailed) }
                return
            }
            // An explicit KEEPTERM_HOME must never launch or fall back to the user's normal app.
            guard !customHome, ContinuousClock.now < deadline else {
                throw Go2ShellError.keepterm(.unavailable)
            }
            if !startedApp {
                try await showApplication()
                startedApp = true
            } else {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Only return nil when no service was listening. Never repeat a request after connecting.
    private func tryOpen(directory: String, command: String) async throws -> Tab? {
        do {
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        guard let socket = try KeeptermSocket(path: socketPath) else { return nil }
                        return try Self.openTab(directory: directory, command: command, request: socket.request)
                    })
                }
            }
        } catch let rejection as KeeptermSocket.Rejection {
            switch rejection.code {
            case "cwd_not_found": throw Go2ShellError.pathNotFound(directory)
            case "protocol_mismatch", "unknown_op": throw Go2ShellError.keepterm(.incompatible)
            default: throw Go2ShellError.keepterm(.sessionFailed)
            }
        }
    }

    struct Tab: Sendable {
        let needsWindow: Bool
        let commandWritten: Bool
    }

    static func openTab(directory: String, command: String,
                        request: (String, [String: Any]) throws -> KeeptermSocket.Result) throws -> Tab {
        let hello = try request("hello", ["protocol": 1, "client": ["name": Go2ShellInfo.appName, "kind": "program"]])
        guard hello.protocol == 1 else { throw Go2ShellError.keepterm(.incompatible) }

        // A PTY can interpret control characters as keystrokes or truncate long input during
        // shell startup. In those cases send the rendered command through the new session's env.
        var spawn: [String: Any] = ["cwd": directory]
        let line: String
        if command.utf8.count > 1000 || command.rangeOfCharacter(from: .controlCharacters) != nil {
            spawn["env"] = ["GO2SHELL_COMMAND": command]
            line = #"eval "$GO2SHELL_COMMAND"; unset GO2SHELL_COMMAND"#
        } else {
            line = command
        }
        let session = try request("session.spawn", spawn)
        guard let id = session.sessionId, !id.isEmpty else {
            throw Go2ShellError.keepterm(.incompatible)
        }

        let tab: KeeptermSocket.Result
        do {
            tab = try request("layout.openTab", ["root": ["type": "pane", "sessionId": id], "select": true])
        } catch let error as KeeptermSocket.Rejection {
            // Only a definite rejection proves this session wasn't attached to a tab.
            if ["unknown_op", "bad_layout", "bad_request"].contains(error.code) {
                _ = try? request("session.kill", ["sessionId": id])
            }
            throw error
        }
        guard let windows = tab.windows, windows >= 0 else { throw Go2ShellError.keepterm(.incompatible) }

        // Only address the new session. Never retry a write whose outcome is uncertain.
        let write = try? request("session.write", [
            "sessionId": id, "requestId": UUID().uuidString, "data": line + "\n",
        ])
        // Keep the tab accessible even if the command wasn't confirmed.
        let reveal = windows > 0 ? try? request("layout.reveal", ["sessionId": id]) : nil
        return Tab(needsWindow: (reveal?.windows ?? 0) == 0, commandWritten: write?.outcome == "written")
    }
}
