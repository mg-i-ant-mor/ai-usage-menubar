import CryptoKit
import Foundation

actor ClaudeProvider: UsageProvider {
    nonisolated let id = ProviderID.claude

    nonisolated let authStore: ClaudeAuthStore
    private let client: ClaudeUsageClient
    private let dateProvider: DateProviding
    /// Nil never renews, so only the app itself launches the CLI.
    private let renewer: ClaudeLoginRenewer?
    private(set) var renewalTask: Task<Void, Never>?
    private var renewal: (fingerprint: Data, at: Date, strikes: Int)?
    private var activeCredentialFingerprint: Data?
    private var rateLimitedUntil: Date?
    private var rateLimitStrikes = 0
    private var resetGrants: ClaudeResetGrants?
    private var resetGrantsCheckedAt: Date?
    private let accountDirectories: @Sendable () -> [String]
    private let makeAccountProvider: @Sendable (String) -> ClaudeProvider
    private var accountProviders: [String: ClaudeProvider] = [:]
    private var lastAccountSnapshots: [String: ProviderSnapshot] = [:]
    private var lastReading: (snapshot: ProviderSnapshot, readAt: Date)?
    /// Logins the usage read turned down, by fingerprint. Each is sent again
    /// only after the read interval, or at once when Claude Code replaces it.
    private var rejections: [Data: (failure: ProviderFailure, at: Date)] = [:]

    /// Claude Code checks its reset grants only occasionally, and Anthropic
    /// answers a polled grants read with `429`.
    static let resetGrantsInterval: TimeInterval = 60 * 60

    /// Claude Code owns its login and renews it. Renewing it here would retire
    /// the refresh token Claude Code holds and log it out, so an expired login
    /// waits for Claude Code, which is asked to renew it; the card keeps its
    /// last reading meanwhile.
    static let waitingForRenewal = ProviderFailure(
        .transient,
        "Waiting for Claude Code to renew its login. Run `claude` if this lasts."
    )

    /// Claude Code renews a login with its refresh token. A login without one
    /// can only be replaced by signing in again.
    static func expiredFailure(_ oauth: ClaudeOAuth) -> ProviderFailure {
        guard oauth.refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty == false else {
            return ProviderFailure(.authentication, "Token expired. Run `claude` to log in again.")
        }
        return waitingForRenewal
    }

    /// Anthropic answers frequent usage reads with an hour of `429`s, so
    /// Claude is read at most this often. Refreshes in between, Refresh
    /// included, show the last reading; a new login is read at once.
    static let minimumReadInterval: TimeInterval = 15 * 60

    init(
        authStore: ClaudeAuthStore = ClaudeAuthStore(),
        client: ClaudeUsageClient = ClaudeUsageClient(),
        dateProvider: DateProviding = SystemDateProvider(),
        renewer: ClaudeLoginRenewer? = nil,
        accountDirectories: @escaping @Sendable () -> [String] = { [] },
        makeAccountProvider: (@Sendable (String) -> ClaudeProvider)? = nil
    ) {
        self.authStore = authStore
        self.client = client
        self.dateProvider = dateProvider
        self.renewer = renewer
        self.accountDirectories = accountDirectories
        self.makeAccountProvider = makeAccountProvider ?? {
            ClaudeProvider(authStore: ClaudeAuthStore(configDirectory: $0), renewer: renewer)
        }
    }

    // ponytail: the default login's failure hides the other accounts too;
    // give each account its own state if that becomes a real case.
    func fetch() async throws -> ProviderSnapshot {
        var snapshot: ProviderSnapshot
        do {
            snapshot = try await fetchPrimary()
        } catch {
            await renewOtherAccounts()
            throw error
        }
        let primary = authStore.account()
        var seen: Set<String> = Set([primary?.key].compactMap { $0 })
        var others: [ProviderAccount] = []

        for directory in accountDirectories() {
            let provider = accountProviders[directory] ?? makeAccountProvider(directory)
            accountProviders[directory] = provider
            let profile = provider.authStore.account()
            if let key = profile?.key, !seen.insert(key).inserted { continue }

            let name = profile?.displayName
                ?? URL(fileURLWithPath: directory).lastPathComponent
            do {
                let account = try await provider.fetch()
                lastAccountSnapshots[directory] = account
                others.append(ProviderAccount(id: directory, name: name, snapshot: account))
            } catch {
                let failure = error as? ProviderFailure
                    ?? ProviderFailure(.transient, "Claude could not be reached.")
                if !failure.preservesLastGood {
                    lastAccountSnapshots[directory] = nil
                }
                others.append(ProviderAccount(
                    id: directory,
                    name: name,
                    snapshot: lastAccountSnapshots[directory],
                    failure: failure
                ))
            }
        }

        if !others.isEmpty {
            snapshot.accountName = primary?.displayName
            snapshot.otherAccounts = others
        }
        return snapshot
    }

    /// The card can't show the other accounts without the default one, but
    /// their expired logins still renew.
    private func renewOtherAccounts() async {
        guard renewer != nil else { return }
        var seen = Set([authStore.account()?.key].compactMap { $0 })
        for directory in accountDirectories() {
            let provider = accountProviders[directory] ?? makeAccountProvider(directory)
            accountProviders[directory] = provider
            if let key = provider.authStore.account()?.key, !seen.insert(key).inserted {
                continue
            }
            _ = try? await provider.fetch()
        }
    }

    private func fetchPrimary() async throws -> ProviderSnapshot {
        let candidates = authStore.loadCandidates().filter(\.hasUsableAccessToken)
        guard !candidates.isEmpty else {
            throw ProviderFailure(
                .authentication,
                "Not logged in. Run `claude` to authenticate."
            )
        }

        let fingerprints = Set(candidates.map { Self.fingerprint($0.oauth) })
        rejections = rejections.filter { fingerprints.contains($0.key) }

        // The first source's failure is the one reported, so a stale copy in
        // a later source can't hide what is wrong with the login in use.
        var firstFailure: ProviderFailure?

        for candidate in candidates {
            do {
                return try await probe(candidate)
            } catch let failure as ProviderFailure
                where failure.kind == .authentication || failure == Self.waitingForRenewal {
                firstFailure = firstFailure ?? failure
            }
        }

        // Every source failed; the first one is the login in use.
        if firstFailure == Self.waitingForRenewal, let login = candidates.first {
            renewIfDue(login.oauth)
        }

        throw firstFailure ?? ProviderFailure(
            .authentication,
            "Not logged in. Run `claude` to authenticate."
        )
    }

    /// Asks Claude Code to renew an expired login; a `401` on a current one is
    /// not something it would renew. The CLI runs in the background, because
    /// the store shows no card until every provider answers. A login that stays
    /// expired backs off like a `429`, and another login starts over.
    private func renewIfDue(_ oauth: ClaudeOAuth) {
        guard let renewer, renewalTask == nil, authStore.hasExpired(oauth) else { return }
        let fingerprint = Self.fingerprint(oauth)
        let now = dateProvider.now()
        var strikes = 0
        if let renewal, renewal.fingerprint == fingerprint {
            let age = now.timeIntervalSince(renewal.at)
            if age >= 0, age < Self.backoff(strikes: renewal.strikes) { return }
            strikes = renewal.strikes
        }
        renewal = (fingerprint, now, strikes + 1)
        let directory = authStore.configurationDirectoryOverride()
        renewalTask = Task.detached { [weak self] in
            renewer.renew(configDirectory: directory)
            await self?.renewalFinished()
        }
    }

    private func renewalFinished() {
        renewalTask = nil
    }

    private func probe(_ state: ClaudeCredentialState) async throws -> ProviderSnapshot {
        guard authStore.hasUsageScope(state.oauth) else {
            throw ProviderFailure(
                .authentication,
                "Re-login for live usage. Run `claude` and sign in again."
            )
        }

        // The reading and the 429 backoff belong to the login in use. Another
        // login takes them over only once it is read or limited itself, so an
        // old copy in another source can't restart them on every refresh.
        let fingerprint = Self.fingerprint(state.oauth)
        let now = dateProvider.now()
        if let rejection = rejections[fingerprint],
           !Self.isDue(lastReadAt: rejection.at, now: now) {
            throw rejection.failure
        }
        if fingerprint == activeCredentialFingerprint {
            if let until = rateLimitedUntil, now < until {
                throw ProviderFailure(
                    .rateLimited,
                    "Claude is rate limited. Try again later.",
                    retryAt: until
                )
            }
            if let lastReading, !Self.isDue(lastReadAt: lastReading.readAt, now: now) {
                return lastReading.snapshot
            }
        }
        if authStore.hasExpired(state.oauth) {
            throw Self.expiredFailure(state.oauth)
        }

        guard let accessToken = nonEmpty(state.oauth.accessToken) else {
            throw ProviderFailure(.authentication, "Claude token is missing. Run `claude` to log in.")
        }

        var readsResetGrants = resetGrantsCheckedAt.map {
            now.timeIntervalSince($0) >= Self.resetGrantsInterval
        } ?? true
        let response = try await readUsage(
            accessToken: accessToken,
            includingResetGrants: &readsResetGrants
        )
        // The login was revoked or expired early, which Claude Code fixes by
        // renewing it, or its organization doesn't allow the read. Neither
        // changes by sending it again.
        if let rejected = Self.organizationBlockFailure(response)
            ?? ([401, 403].contains(response.statusCode)
                ? Self.expiredFailure(state.oauth) : nil) {
            rejections[fingerprint] = (rejected, dateProvider.now())
            throw rejected
        }

        if response.statusCode == 429 {
            activateCooldown(for: fingerprint)
            let failedAt = dateProvider.now()
            // Anthropic budgets this endpoint per account and keeps its own
            // penalty, so repeated limits wait progressively longer.
            rateLimitStrikes += 1
            let retryAt = max(
                ProviderParsing.retryDate(from: response, now: failedAt),
                failedAt.addingTimeInterval(Self.backoff(strikes: rateLimitStrikes))
            )
            rateLimitedUntil = retryAt
            throw ProviderFailure(
                .rateLimited,
                "Claude is rate limited. Try again later.",
                retryAt: retryAt
            )
        }

        let fetchedAt = dateProvider.now()
        if readsResetGrants, (200..<300).contains(response.statusCode) {
            resetGrants = ClaudeUsageMapper.resetGrants(from: response)
            resetGrantsCheckedAt = fetchedAt
        }
        let snapshot = try ClaudeUsageMapper.map(
            response: response,
            credentials: state.oauth,
            resets: resetGrants?.resets(at: fetchedAt),
            now: fetchedAt
        )
        activeCredentialFingerprint = fingerprint
        rateLimitedUntil = nil
        rateLimitStrikes = 0
        lastReading = (snapshot, fetchedAt)
        return snapshot
    }

    /// Whether Claude can be read again. A clock set back reads again too,
    /// rather than waiting out the change.
    static func isDue(lastReadAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(lastReadAt)
        return age < 0 || age >= minimumReadInterval
    }

    /// A `403` that names the organization's own setting. Signing in again
    /// cannot change it, so it is reported as it is.
    static func organizationBlockFailure(_ response: HTTPResponse) -> ProviderFailure? {
        guard response.statusCode == 403,
              let body = try? ProviderParsing.object(from: response.body),
              let error = ProviderParsing.object(body["error"]),
              let details = ProviderParsing.object(error["details"]),
              ProviderParsing.string(details["error_code"]) == "oauth_not_allowed_for_organization"
        else {
            return nil
        }
        return ProviderFailure(
            .authentication,
            "This Claude organization doesn't allow OAuth sign-ins, " +
                "so its usage can't be read."
        )
    }

    /// Five minutes, doubling with each consecutive limit, up to an hour.
    static func backoff(strikes: Int) -> TimeInterval {
        let doublings = Double(min(max(strikes - 1, 0), 4))
        return min(300 * pow(2, doublings), 3_600)
    }

    /// Reads usage, with the reset grants when they are due. Anthropic limits
    /// the grants read on its own, so a `429` there postpones only the grants
    /// for an hour and the usage is read again without them.
    private func readUsage(
        accessToken: String,
        includingResetGrants: inout Bool
    ) async throws -> HTTPResponse {
        let response = try await sendUsage(
            accessToken: accessToken,
            includingResetGrants: includingResetGrants
        )
        guard includingResetGrants, response.statusCode == 429 else {
            return response
        }
        resetGrantsCheckedAt = dateProvider.now()
        includingResetGrants = false
        return try await sendUsage(accessToken: accessToken, includingResetGrants: false)
    }

    private func sendUsage(
        accessToken: String,
        includingResetGrants: Bool
    ) async throws -> HTTPResponse {
        do {
            return try await client.fetchUsage(
                accessToken: accessToken,
                includingResetGrants: includingResetGrants
            )
        } catch {
            throw transportFailure(error)
        }
    }

    /// Makes `fingerprint` the login in use, starting without a reading or a
    /// backoff when it wasn't already.
    private func activateCooldown(for fingerprint: Data) {
        guard fingerprint != activeCredentialFingerprint else { return }
        activeCredentialFingerprint = fingerprint
        rateLimitedUntil = nil
        rateLimitStrikes = 0
        lastReading = nil
    }

    private func transportFailure(_ error: Error) -> ProviderFailure {
        if let failure = error as? ProviderFailure {
            return failure
        }
        return ProviderFailure(.transient, "Claude could not be reached.")
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    private static func fingerprint(_ oauth: ClaudeOAuth) -> Data {
        var pair = Data(SHA256.hash(data: Data((oauth.accessToken ?? "").utf8)))
        pair.append(contentsOf: SHA256.hash(data: Data((oauth.refreshToken ?? "").utf8)))
        return Data(SHA256.hash(data: pair))
    }
}
