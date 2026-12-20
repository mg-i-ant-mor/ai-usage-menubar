import XCTest
@testable import AIUsage

final class ClaudeLoginRenewalTests: XCTestCase {
    func testRenewalLeavesTheDefaultLoginWithoutAConfigDirectory() throws {
        let runner = ClaudeCLIRunner()
        ClaudeLoginRenewer(runner: runner, searchPath: { "/shell/bin" })
            .renew(configDirectory: nil)

        let call = try XCTUnwrap(runner.recordedCalls().first)
        XCTAssertNil(call.environment["CLAUDE_CONFIG_DIR"])
        XCTAssertEqual(call.environment["PATH"]?.hasPrefix("/shell/bin:"), true)
        XCTAssertEqual(call.executable, "/usr/bin/env")
        // A neutral directory: an app opened from Finder runs in `/`. The
        // variables that would replace the stored login are removed, and so is
        // an inherited config directory.
        XCTAssertEqual(call.arguments, [
            "-C", NSTemporaryDirectory(),
            "-u", "ANTHROPIC_API_KEY",
            "-u", "ANTHROPIC_AUTH_TOKEN",
            "-u", "CLAUDE_CODE_OAUTH_TOKEN",
            "-u", "CLAUDE_CONFIG_DIR",
            "claude"
        ] + ClaudeLoginRenewer.arguments)
        XCTAssertEqual(call.timeout, ClaudeLoginRenewer.timeout)
    }

    func testRenewalPassesTheConfigDirectoryOfASecondLoginUnchanged() throws {
        let runner = ClaudeCLIRunner()
        // The string names the Keychain service, so it must not be rewritten.
        ClaudeLoginRenewer(runner: runner, searchPath: { nil })
            .renew(configDirectory: "/Users/me/.claude-team/")

        let call = try XCTUnwrap(runner.recordedCalls().first)
        XCTAssertEqual(call.environment["CLAUDE_CONFIG_DIR"], "/Users/me/.claude-team/")
        XCTAssertFalse(call.arguments.contains("CLAUDE_CONFIG_DIR"))
    }

    func testExpiredLoginAsksClaudeCodeToRenewIt() async {
        let keychain = MemoryKeychain(currentUser: [Self.service: login(expiresIn: -60)])
        let stored = keychain.currentValue(service: Self.service)
        let http = MockHTTPClient([])
        let runner = ClaudeCLIRunner()
        let provider = makeProvider(keychain: keychain, http: http, runner: runner)

        let result = await failure(of: provider)
        await provider.renewalTask?.value

        XCTAssertEqual(result, ClaudeProvider.waitingForRenewal)
        XCTAssertEqual(runner.recordedCalls().count, 1)
        XCTAssertNil(runner.recordedCalls().first?.environment["CLAUDE_CONFIG_DIR"])
        let requests = await http.capturedRequests()
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(keychain.currentValue(service: Self.service), stored)
    }

    func testRenewedLoginIsReadOnTheNextRefresh() async throws {
        let keychain = MemoryKeychain(currentUser: [Self.service: login(expiresIn: -60)])
        let renewed = login("renewed", expiresIn: 28_800)
        let runner = ClaudeCLIRunner {
            try? keychain.writeGenericPasswordForCurrentUser(service: Self.service, value: renewed)
        }
        let http = MockHTTPClient([httpResponse(json: #"{"five_hour": {"utilization": 31}}"#)])
        let provider = makeProvider(keychain: keychain, http: http, runner: runner)

        _ = await failure(of: provider)
        await provider.renewalTask?.value
        let snapshot = try await provider.fetch()

        XCTAssertEqual(snapshot.sessionWindow?.usedPercent, 31)
        let requests = await http.capturedRequests()
        XCTAssertEqual(requests.first?.headers["Authorization"], "Bearer renewed")
        XCTAssertEqual(runner.recordedCalls().count, 1)
    }

    func testFailedRenewalKeepsTheWarningAndBacksOff() async throws {
        let keychain = MemoryKeychain(currentUser: [Self.service: login(expiresIn: -60)])
        let runner = ClaudeCLIRunner()
        let date = MutableDateProvider(now)
        let provider = makeProvider(keychain: keychain, date: date, runner: runner)

        // Seconds since the previous refresh, and launches expected after it:
        // the retries wait 5 minutes, then 10.
        for (wait, launches) in [(0, 1), (299, 1), (1, 2), (599, 2), (1, 3)] {
            date.advance(by: TimeInterval(wait))
            let result = await failure(of: provider)
            await provider.renewalTask?.value
            XCTAssertEqual(result, ClaudeProvider.waitingForRenewal)
            XCTAssertEqual(runner.recordedCalls().count, launches, "after \(wait)s")
        }

        // Another expired login starts over.
        try keychain.writeGenericPasswordForCurrentUser(
            service: Self.service,
            value: login("another", expiresIn: -60)
        )
        _ = await failure(of: provider)
        await provider.renewalTask?.value
        XCTAssertEqual(runner.recordedCalls().count, 4)
    }

    func testNoRenewalWithoutRefreshToken() async {
        let keychain = MemoryKeychain(currentUser: [
            Self.service: login(expiresIn: -60, refreshToken: nil)
        ])
        let runner = ClaudeCLIRunner()
        let provider = makeProvider(keychain: keychain, runner: runner)

        let result = await failure(of: provider)
        await provider.renewalTask?.value

        XCTAssertEqual(result?.message, "Token expired. Run `claude` to log in again.")
        XCTAssertTrue(runner.recordedCalls().isEmpty)
    }

    func testNoRenewalForARejectedButCurrentToken() async {
        let keychain = MemoryKeychain(currentUser: [Self.service: login(expiresIn: 3_600)])
        let runner = ClaudeCLIRunner()
        let provider = makeProvider(
            keychain: keychain,
            http: MockHTTPClient([httpResponse(401)]),
            runner: runner
        )

        let result = await failure(of: provider)
        await provider.renewalTask?.value

        XCTAssertEqual(result, ClaudeProvider.waitingForRenewal)
        XCTAssertTrue(runner.recordedCalls().isEmpty)
    }

    func testNoRenewalWhileAnotherSourceIsCurrent() async throws {
        let keychain = MemoryKeychain(currentUser: [Self.service: login(expiresIn: -60)])
        let files = MemoryFiles([
            "~/.claude/.credentials.json": login("file", expiresIn: 3_600)
        ])
        let runner = ClaudeCLIRunner()
        let provider = makeProvider(
            keychain: keychain,
            files: files,
            http: MockHTTPClient([httpResponse(json: #"{"five_hour": {"utilization": 31}}"#)]),
            runner: runner
        )

        _ = try await provider.fetch()
        await provider.renewalTask?.value

        XCTAssertTrue(runner.recordedCalls().isEmpty)
    }

    func testEachAccountIsRenewedInItsOwnConfigDirectory() async throws {
        let keychain = MemoryKeychain(currentUser: [
            Self.service: login(expiresIn: 3_600),
            Self.teamService: login("team", expiresIn: -60)
        ])
        let runner = ClaudeCLIRunner()
        let team = makeProvider(keychain: keychain, runner: runner, configDirectory: Self.team)
        let provider = makeProvider(
            keychain: keychain,
            http: MockHTTPClient([httpResponse(json: #"{"five_hour": {"utilization": 10}}"#)]),
            runner: runner,
            secondLogin: team
        )

        let snapshot = try await provider.fetch()
        await provider.renewalTask?.value
        await team.renewalTask?.value

        XCTAssertEqual(snapshot.otherAccounts.first?.failure, ClaudeProvider.waitingForRenewal)
        XCTAssertEqual(
            runner.recordedCalls().map { $0.environment["CLAUDE_CONFIG_DIR"] },
            [Self.team]
        )
    }

    func testNoSecondLaunchWhileARenewalIsRunning() async {
        let keychain = MemoryKeychain(currentUser: [Self.service: login(expiresIn: -60)])
        let release = DispatchSemaphore(value: 0)
        let runner = ClaudeCLIRunner { _ = release.wait(timeout: .now() + 10) }
        let date = MutableDateProvider(now)
        let provider = makeProvider(keychain: keychain, date: date, runner: runner)

        _ = await failure(of: provider)
        let running = await provider.renewalTask
        // Past the backoff, so only the running CLI holds the next launch back.
        date.advance(by: 3_600)
        _ = await failure(of: provider)
        let afterSecondRefresh = await provider.renewalTask

        XCTAssertNotNil(running)
        XCTAssertEqual(afterSecondRefresh, running)
        release.signal()
        release.signal()
        await afterSecondRefresh?.value
        XCTAssertEqual(runner.recordedCalls().count, 1)
    }

    func testOtherAccountsAreRenewedWhenTheDefaultLoginFails() async {
        let keychain = MemoryKeychain(currentUser: [
            Self.teamService: login("team", expiresIn: -60)
        ])
        let runner = ClaudeCLIRunner()
        let team = makeProvider(keychain: keychain, runner: runner, configDirectory: Self.team)
        let provider = makeProvider(keychain: keychain, runner: runner, secondLogin: team)

        let result = await failure(of: provider)
        await team.renewalTask?.value

        XCTAssertEqual(result?.message, "Not logged in. Run `claude` to authenticate.")
        XCTAssertEqual(
            runner.recordedCalls().map { $0.environment["CLAUDE_CONFIG_DIR"] },
            [Self.team]
        )
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let service = "Claude Code-credentials"
    private static let team = "/Users/me/.claude-team"
    private static let teamService = "\(service)-\(ProviderParsing.shortSHA256(team))"

    private func login(
        _ token: String = "access",
        expiresIn: TimeInterval,
        refreshToken: String? = "refresh"
    ) -> String {
        encodedJSON(ClaudeCredentialsDocument(claudeAiOauth: ClaudeOAuth(
            accessToken: token,
            refreshToken: refreshToken,
            expiresAt: (now.timeIntervalSince1970 + expiresIn) * 1_000,
            scopes: ["user:profile"]
        )))
    }

    private func makeProvider(
        keychain: MemoryKeychain,
        files: MemoryFiles = MemoryFiles(),
        http: MockHTTPClient = MockHTTPClient([]),
        date: DateProviding? = nil,
        runner: ClaudeCLIRunner,
        configDirectory: String? = nil,
        secondLogin: ClaudeProvider? = nil
    ) -> ClaudeProvider {
        let date = date ?? FixedDateProvider(value: now)
        var makeAccountProvider: (@Sendable (String) -> ClaudeProvider)?
        if let secondLogin { makeAccountProvider = { _ in secondLogin } }
        return ClaudeProvider(
            authStore: ClaudeAuthStore(
                environment: MockEnvironment(),
                files: files,
                keychain: keychain,
                dateProvider: date,
                configDirectory: configDirectory
            ),
            client: ClaudeUsageClient(http: http),
            dateProvider: date,
            renewer: ClaudeLoginRenewer(runner: runner, searchPath: { nil }),
            accountDirectories: { secondLogin == nil ? [] : [Self.team] },
            makeAccountProvider: makeAccountProvider
        )
    }
}

/// Stands in for the `claude` CLI: records each launch and can act like it.
private final class ClaudeCLIRunner: ProcessRunning, @unchecked Sendable {
    struct Call {
        let executable: String
        let arguments: [String]
        let environment: [String: String]
        let timeout: TimeInterval
    }

    private let lock = NSLock()
    private var calls: [Call] = []
    private let onRun: @Sendable () -> Void

    init(onRun: @escaping @Sendable () -> Void = {}) {
        self.onRun = onRun
    }

    func run(
        executable: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) throws -> ProcessResult {
        lock.withLock {
            calls.append(Call(
                executable: executable,
                arguments: arguments,
                environment: environment,
                timeout: timeout
            ))
        }
        onRun()
        return ProcessResult(exitCode: 0, stdout: "", stderr: "")
    }

    func recordedCalls() -> [Call] {
        lock.withLock { calls }
    }
}
