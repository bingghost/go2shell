import AppKit
import Go2ShellCore

/// Keepterm is single-window. It starts its local service when its window opens.
@MainActor
struct KeeptermLauncher: TerminalLauncher {
    let appURL: URL

    func open(directory: URL, command: String, mode: OpenMode) async throws {
        try await KeeptermClient().openTab(directory: directory.path, command: command) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.promptsUserIfNeeded = true
            do {
                _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
            } catch {
                throw Go2ShellError.keepterm(.unavailable)
            }
        }
    }
}
