# Repository Guidelines

Go2Shell opens a terminal in the current Finder folder. Development requires macOS 14+ and Swift 6 from Xcode or the Command Line Tools.

## Project Structure

- `Package.swift` defines two production targets and one test target.
- `Sources/Go2ShellCore/` handles launch routing, command templates, shell quoting, settings, and terminal capabilities. Keep it free of AppKit.
- `Sources/Go2Shell/` contains the app entry point, Finder integration, `Launchers/`, and SwiftUI views in `Settings/`. When adding a terminal, define its capabilities in `TerminalKind.swift` and register it in `LauncherFactory.make(for:)`.
- `Resources/` holds the app icon, property list, entitlements, and translations. See `docs/02-TECH-DESIGN.md` for the launch flow.

## Build, Test, and Run

Run commands from the repository root. Swift Package Manager compiles the code. The Makefile assembles and signs the app bundle.

| Command | Purpose |
| --- | --- |
| `make build` | Build and verify the signed release bundle at `.build/Go2Shell.app`. |
| `make run` | Build and open the release app locally. |
| `make build CONFIG=debug` | Build `.build/dev/Go2Shell.app` for debugging. |
| `make test` | Run the full unit suite with `swift test`. |
| `swift test --filter LaunchRouterTests` | Run only the launch routing suite. |

## Coding Style and Safety

Use four spaces, UpperCamelCase for types, and lowerCamelCase for functions and properties. Match nearby Swift files. No formatter or linter is configured.

Keep AppleScript source constant. Pass runtime values through `AppleScriptRunner.call`. Render shell commands with `CommandTemplate.render(path:)`, which quotes paths using `ShellQuote.quote`.

Use `L("key")` for UI text. Update both `Resources/en.lproj/Localizable.strings` and `Resources/zh-Hans.lproj/Localizable.strings`.

## Testing Guidelines

Add Swift Testing suites in `Tests/Go2ShellCoreTests/`. Match the file and suite names, as in `@Suite struct ShellQuoteTests` in `ShellQuoteTests.swift`. Use `@Test` and `#expect`. For path changes, cover spaces, apostrophes, newlines, and Unicode. No numeric coverage threshold is configured.

## Commits and Pull Requests

Use short imperative subjects such as `Add settings window screenshot to both READMEs`. Prefix milestone commits with `M<n>:` and update `docs/04-DEV-PLAN.md`. Keep `README.md` and `README.zh-CN.md` in sync.

Run `make test` and `make build` before opening a PR. Describe the behavior change, link related issues, and report automated results separately from manual Finder checks. For terminal bugs, include macOS and terminal versions plus relevant logs. Screenshots help reviewers assess UI changes.
