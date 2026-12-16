import Foundation

struct ClaudeOAuth: Codable, Equatable, Sendable {
    var accessToken: String?
    var refreshToken: String?
    var expiresAt: Double?
    var subscriptionType: String?
    var rateLimitTier: String?
    var scopes: [String]?
    var accountUuid: String?
    var organizationUuid: String?
}

struct ClaudeCredentialsDocument: Codable, Equatable, Sendable {
    var claudeAiOauth: ClaudeOAuth?
}

struct ClaudeCredentialState: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case file
        case keychainCurrentUser(service: String)
        case keychainLegacy(service: String)
    }

    var oauth: ClaudeOAuth
    let source: Source

    var hasUsableAccessToken: Bool {
        oauth.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
}

struct ClaudeAuthStore: Sendable {
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    /// The same usage read with Claude Code's reset-grant inventory
    /// (`cedar_ember`) included. Anthropic throttles this variant when it is
    /// polled, so it replaces the plain read at most once an hour.
    static let usageWithResetGrantsURL = URL(
        string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1"
    )!
    static let requiredUsageScope = "user:profile"

    let environment: EnvironmentReading
    let files: TextFileAccessing
    let keychain: KeychainAccessing
    let dateProvider: DateProviding
    /// A second login's `CLAUDE_CONFIG_DIR`. Nil reads the default login.
    let configDirectory: String?

    init(
        environment: EnvironmentReading = ProcessEnvironmentReader(),
        files: TextFileAccessing = LocalTextFileAccessor(),
        keychain: KeychainAccessing = SecurityKeychainAccessor(),
        dateProvider: DateProviding = SystemDateProvider(),
        configDirectory: String? = nil
    ) {
        self.environment = environment
        self.files = files
        self.keychain = keychain
        self.dateProvider = dateProvider
        self.configDirectory = configDirectory
    }

    /// Config directories of other Claude Code logins, by the
    /// `~/.claude-<name>` convention for `CLAUDE_CONFIG_DIR`.
    static func additionalConfigDirectories(
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []
        return names
            .filter { $0.hasPrefix(".claude-") || $0.hasPrefix(".claude_") }
            .sorted()
            .map { "\(home)/\($0)" }
            .filter { FileManager.default.fileExists(atPath: "\($0)/.claude.json") }
    }

    /// Who this login is. The credential names the account; `.claude.json`
    /// adds the email and organization name, but only when it describes the
    /// same organization: other Claude Code clients (the desktop app's
    /// sessions) rewrite the default `.claude.json` with their own account.
    func account() -> ClaudeAccountProfile? {
        let path = configurationDirectoryOverride().map { "\($0)/.claude.json" }
            ?? "~/.claude.json"
        let profile = (try? files.readText(path))
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode(ClaudeProfileDocument.self, from: $0) }?
            .oauthAccount
        guard let oauth = loadCandidates().first?.oauth,
              let accountUuid = oauth.accountUuid else {
            return profile
        }
        if profile?.accountUuid == accountUuid,
           profile?.organizationUuid == oauth.organizationUuid {
            return profile
        }
        return ClaudeAccountProfile(
            accountUuid: accountUuid,
            organizationUuid: oauth.organizationUuid,
            emailAddress: nil,
            organizationName: oauth.subscriptionType.map { "Claude \($0.capitalized)" }
        )
    }

    func loadCandidates() -> [ClaudeCredentialState] {
        var candidates: [ClaudeCredentialState] = []
        if let keychain = loadKeychainCredentials() {
            candidates.append(keychain)
        }
        if let file = loadFileCredentials() {
            candidates.append(file)
        }
        return candidates
    }

    /// Whether the access token is past `expiresAt` (epoch milliseconds).
    /// Without an expiry the token is tried, and a `401` tells.
    func hasExpired(_ oauth: ClaudeOAuth) -> Bool {
        guard let expiresAt = oauth.expiresAt else { return false }
        return expiresAt <= dateProvider.now().timeIntervalSince1970 * 1_000
    }

    func hasUsageScope(_ oauth: ClaudeOAuth) -> Bool {
        guard let scopes = oauth.scopes, !scopes.isEmpty else { return true }
        return scopes.contains(Self.requiredUsageScope)
    }

    private func loadKeychainCredentials() -> ClaudeCredentialState? {
        for service in keychainServiceCandidates() {
            if let value = try? keychain.readGenericPasswordForCurrentUser(service: service),
               let state = credentialState(
                value,
                source: .keychainCurrentUser(service: service)
               ) {
                return state
            }
            if let value = try? keychain.readGenericPassword(service: service),
               let state = credentialState(
                value,
                source: .keychainLegacy(service: service)
               ) {
                return state
            }
        }
        return nil
    }

    private func loadFileCredentials() -> ClaudeCredentialState? {
        let path = credentialsPath()
        guard files.exists(path),
              let value = try? files.readText(path)
        else {
            return nil
        }
        return credentialState(value, source: .file)
    }

    private func credentialState(
        _ value: String,
        source: ClaudeCredentialState.Source
    ) -> ClaudeCredentialState? {
        guard
            let document = ProviderParsing.decodeWithHexFallback(
                value,
                as: ClaudeCredentialsDocument.self
            ),
            let oauth = document.claudeAiOauth,
            oauth.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        else {
            return nil
        }
        return ClaudeCredentialState(oauth: oauth, source: source)
    }

    private func keychainServiceCandidates() -> [String] {
        let base = "Claude Code-credentials"
        guard let directory = configurationDirectoryOverride() else {
            return [base]
        }
        let normalized = directory.precomposedStringWithCanonicalMapping
        let hashed = "\(base)-\(ProviderParsing.shortSHA256(normalized))"
        // A second login must never fall back to the default one.
        return configDirectory == nil ? [hashed, base] : [hashed]
    }

    private func credentialsPath() -> String {
        "\(configurationDirectoryOverride() ?? "~/.claude")/.credentials.json"
    }

    private func configurationDirectoryOverride() -> String? {
        if let configDirectory { return configDirectory }
        guard let value = environment.value(for: "CLAUDE_CONFIG_DIR")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }
}

struct ClaudeAccountProfile: Decodable, Equatable, Sendable {
    var accountUuid: String?
    var organizationUuid: String?
    var emailAddress: String?
    var organizationName: String?

    /// Team organizations have a real name; personal ones are called
    /// "<email>'s Organization", where the email reads better.
    var displayName: String? {
        if let organizationName, !organizationName.hasSuffix("'s Organization") {
            return organizationName
        }
        return emailAddress ?? organizationName
    }

    var key: String? {
        guard let accountUuid else { return nil }
        return "\(accountUuid)/\(organizationUuid ?? "")"
    }
}

private struct ClaudeProfileDocument: Decodable {
    var oauthAccount: ClaudeAccountProfile?
}
