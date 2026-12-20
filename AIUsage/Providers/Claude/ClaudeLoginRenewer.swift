import Foundation

/// Asks Claude Code to renew its own login. AI Usage never renews it.
struct ClaudeLoginRenewer: Sendable {
    /// `/usage` renews an expired login without calling the model, so it uses
    /// no quota.
    static let arguments = [
        "-p", "/usage", "--no-session-persistence", "--safe-mode",
        "--tools", "", "--model", "haiku"
    ]
    /// Long on purpose: killing the CLI halfway through a renewal can lose the
    /// new token.
    static let timeout: TimeInterval = 60

    var runner: ProcessRunning = SystemProcessRunner()
    var searchPath: @Sendable () -> String? = { LoginShellEnvironment.shared.value(for: "PATH") }

    /// Blocks until the CLI exits. The result shows in the stored login, not in
    /// the exit status, so nothing is returned.
    func renew(configDirectory: String?) {
        // An app opened from Finder has a minimal `PATH`.
        var environment = ["PATH": [
            searchPath(), "\(NSHomeDirectory())/.local/bin",
            "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"
        ].compactMap { $0 }.joined(separator: ":")]
        environment["CLAUDE_CONFIG_DIR"] = configDirectory
        var unset = ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN"]
        if configDirectory == nil { unset.append("CLAUDE_CONFIG_DIR") }
        // A missing CLI makes `env` exit with 127, and the warning stays.
        _ = try? runner.run(
            executable: "/usr/bin/env",
            arguments: ["-C", NSTemporaryDirectory()]
                + unset.flatMap { ["-u", $0] } + ["claude"] + Self.arguments,
            environment: environment,
            timeout: Self.timeout
        )
    }
}
