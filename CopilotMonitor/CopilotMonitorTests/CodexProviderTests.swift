import XCTest
@testable import OpenCode_Bar

final class CodexProviderTests: XCTestCase {
    
    var provider: CodexProvider!
    
    override func setUp() {
        super.setUp()
        provider = CodexProvider()
    }
    
    override func tearDown() {
        provider = nil
        super.tearDown()
    }
    
    func testProviderIdentifier() {
        XCTAssertEqual(provider.identifier, .codex)
    }
    
    func testProviderType() {
        XCTAssertEqual(provider.type, .quotaBased)
    }

    func testRetriesSameAccountWithCodexTokenAfterHTTP401() async throws {
        let result = try await fetchNativeAccounts(statuses: [401, 200])
        XCTAssertEqual(result.accounts?.count, 1)
        XCTAssertEqual(result.details?.authSource, "codex-auth-fixture")
        XCTAssertEqual(result.details?.dailyUsage, 25)
        XCTAssertNotNil(result.details?.primaryReset)
        XCTAssertEqual(CodexUsageURLProtocol.attempts.map(\.token), ["Bearer open-token", "Bearer native-token"])
        XCTAssertEqual(CodexUsageURLProtocol.attempts.map(\.accountID), ["test-account", "test-account"])
        XCTAssertTrue(CodexUsageURLProtocol.attempts.allSatisfy {
            $0.url == "https://chatgpt.com/backend-api/wham/usage" && $0.method == "GET"
        })
    }

    func testRetryPreservesMergedIdentityAndSubscriptionKey() async throws {
        let accounts = TokenManager.shared.dedupeOpenAIAccounts([
            authFixture(.opencodeAuth, id: "workspace", email: "fixture@example.com"),
            authFixture(.openCodeMultiAuth, id: "workspace", email: nil, refreshToken: "multi-refresh-fixture"),
            authFixture(.codexAuth, id: "workspace", email: nil)
        ])
        let merged = try XCTUnwrap(accounts.first)
        XCTAssertEqual(merged.refreshToken, "multi-refresh-fixture")
        XCTAssertFalse(TokenManager.shared.canRefreshOpenAIMultiAuthAccount(merged))
        XCTAssertNil(merged.alternateAccounts.first?.refreshToken)

        let initial = try await fetchAccounts(accounts, statuses: [200])
        let retried = try await fetchAccounts(accounts, statuses: [401, 200])
        let initialAccount = try XCTUnwrap(initial.accounts?.first)
        let retriedAccount = try XCTUnwrap(retried.accounts?.first)

        XCTAssertEqual(retriedAccount.accountId, "workspace")
        XCTAssertEqual(retriedAccount.details?.email, "fixture@example.com")
        XCTAssertEqual(retriedAccount.details?.authSource, "codex-auth-fixture")
        XCTAssertEqual(retriedAccount.details?.authUsageSummary, "OpenCode + OpenCode Multi Auth + Codex")
        XCTAssertEqual(subscriptionKey(for: retriedAccount), subscriptionKey(for: initialAccount))
        XCTAssertEqual(CodexUsageURLProtocol.attempts.map(\.token), ["Bearer open-token", "Bearer native-token"])
        XCTAssertEqual(CodexUsageURLProtocol.attempts.map(\.accountID), ["workspace", "workspace"])
    }

    func testSameEmailWorkspacesStayVisibleButShareTheEmailSubscriptionKey() async throws {
        let accounts = TokenManager.shared.dedupeOpenAIAccounts([
            authFixture(.opencodeAuth, id: "personal"),
            authFixture(.codexAuth, id: "team")
        ])
        let result = try await fetchAccounts(accounts, statuses: [200, 200])
        let workspaces = try XCTUnwrap(result.accounts)

        XCTAssertEqual(workspaces.map(\.accountId), ["personal", "team"])
        XCTAssertEqual(workspaces.map { $0.details?.email }, ["fixture@example.com", "fixture@example.com"])
        XCTAssertEqual(workspaces.map { $0.details?.dailyUsage }, [25, 25])
        XCTAssertEqual(workspaces.map(\.subscriptionId), ["fixture@example.com", "fixture@example.com"])
        // A shared key is counted once, so one plan cannot be added twice.
        XCTAssertEqual(Set(workspaces.map(subscriptionKey(for:))).count, 1)
    }

    func testSubscriptionKeyIsStableWhenWorkspacesAreAddedRemovedOrFail() async throws {
        let single = try await fetchAccounts([authFixture(.opencodeAuth, id: "personal")], statuses: [200])
        let both = try await fetchAccounts(
            TokenManager.shared.dedupeOpenAIAccounts([
                authFixture(.opencodeAuth, id: "personal"),
                authFixture(.codexAuth, id: "team")
            ]),
            statuses: [200, 200]
        )
        let partial = try await fetchAccounts(
            TokenManager.shared.dedupeOpenAIAccounts([
                authFixture(.opencodeAuth, id: "personal"),
                authFixture(.codexAuth, id: "team")
            ]),
            statuses: [403, 200]
        )
        let original = SubscriptionSettingsManager.shared.subscriptionKey(for: .codex, accountId: "fixture@example.com")

        XCTAssertEqual(single.accounts.map { $0.map(subscriptionKey(for:)) }, [original])
        XCTAssertEqual(both.accounts.map { $0.map(subscriptionKey(for:)) }, [original, original])
        XCTAssertEqual(partial.accounts.map { $0.map(subscriptionKey(for:)) }, [original])
    }

    func testSubscriptionKeyFallsBackToAccountIDWithoutEmail() async throws {
        let result = try await fetchAccounts([authFixture(.codexAuth, id: "workspace", email: nil)], statuses: [200])
        XCTAssertEqual(result.accounts?.first?.subscriptionId, "workspace")
    }

    func testDiscoveryKeepsDistinctMultiAuthWorkspacesWithSameEmail() {
        let accounts = TokenManager.shared.dedupeOpenAIAccounts([
            authFixture(.opencodeAuth, id: "personal"),
            authFixture(.openCodeMultiAuth, id: "team")
        ])

        XCTAssertEqual(accounts.map(\.accountId), ["personal", "team"])
    }

    func testMatchingAccountIDStillMergesEvenWhenUsageDiffers() async throws {
        let accounts = [
            authFixture(.opencodeAuth, id: "workspace"),
            authFixture(.codexAuth, id: "workspace")
        ]
        let result = try await fetchAccounts(accounts, statuses: [200, 200], usedPercent: [25, 60])

        XCTAssertEqual(result.accounts?.map(\.accountId), ["workspace"])
        XCTAssertEqual(result.details?.dailyUsage, 25)
        XCTAssertEqual(result.details?.authUsageSummary, "OpenCode + Codex")
    }

    func testIdentitylessUsageCanMergeWithoutBridgingDistinctWorkspaces() async throws {
        let accounts = [
            authFixture(.opencodeAuth, id: nil),
            authFixture(.codexAuth, id: "personal"),
            authFixture(.openCodeMultiAuth, id: "team")
        ]
        let result = try await fetchAccounts(accounts, statuses: [200, 200, 200])

        XCTAssertEqual(result.accounts?.map(\.accountId), ["personal", "team"])
        XCTAssertEqual(result.accounts?.first?.details?.authUsageSummary, "OpenCode + Codex")
    }

    func testIdentitylessAccountsStillMergeOnlyMatchingUsage() async throws {
        let accounts = [
            authFixture(.opencodeAuth, id: nil),
            authFixture(.codexAuth, id: nil)
        ]
        let matching = try await fetchAccounts(accounts, statuses: [200, 200])
        let different = try await fetchAccounts(accounts, statuses: [200, 200], usedPercent: [25, 60])

        XCTAssertEqual(matching.accounts?.count, 1)
        XCTAssertEqual(different.accounts?.count, 2)
    }

    func testDiscoveryStillBridgesPluginLocalIDsWithSameEmail() {
        let accounts = TokenManager.shared.dedupeOpenAIAccounts([
            authFixture(.codexAuth, id: "workspace"),
            authFixture(.openCodeMultiAuth, id: "plugin-local-id", token: "opaque-multi-token"),
            authFixture(.openCodeAnthropicAuthCodexCache, id: "plugin-cache-id")
        ])

        XCTAssertEqual(accounts.map(\.accountId), ["workspace"])
        XCTAssertEqual(accounts.first?.accessToken, "native-token")
    }

    func testDiscoveryComparesCodexLBByChatGPTWorkspaceID() {
        let same = TokenManager.shared.dedupeOpenAIAccounts([
            authFixture(.codexAuth, id: "workspace"),
            authFixture(.codexLB, id: "lb-row-1", externalUsageAccountId: "workspace")
        ])
        let distinct = TokenManager.shared.dedupeOpenAIAccounts([
            authFixture(.codexAuth, id: "workspace"),
            authFixture(.codexLB, id: "lb-row-1", externalUsageAccountId: "team")
        ])

        XCTAssertEqual(same.map(\.accountId), ["workspace"])
        XCTAssertEqual(distinct.map(\.accountId), ["workspace", "lb-row-1"])
    }

    func testPluginLocalAccountIDStillMergesMatchingUsage() async throws {
        let accounts = [
            authFixture(.codexAuth, id: "workspace", email: nil),
            authFixture(.openCodeMultiAuth, id: "plugin-local-id", email: nil, token: "opaque-multi-token")
        ]
        let result = try await fetchAccounts(accounts, statuses: [200, 200])

        XCTAssertEqual(result.accounts?.map(\.accountId), ["workspace"])
        XCTAssertEqual(result.accounts?.first?.subscriptionId, "workspace")
    }

    func testRawAccountIDCollisionKeepsDistinctWorkspaces() {
        let multiAuth = authFixture(.openCodeMultiAuth, id: "shared-id", token: syntheticAccessToken(accountId: "team"))
        let codexLB = authFixture(.codexLB, id: "shared-id", externalUsageAccountId: "team")
        let pluginWithoutClaim = authFixture(.openCodeMultiAuth, id: "shared-id", token: "opaque-multi-token")

        for other in [multiAuth, codexLB] {
            let accounts = TokenManager.shared.dedupeOpenAIAccounts([authFixture(.codexAuth, id: "shared-id"), other])
            XCTAssertEqual(accounts.count, 2, "\(other.source)")
            XCTAssertEqual(Set(accounts.compactMap { TokenManager.shared.openAIWorkspaceId(for: $0) }), ["shared-id", "team"])
        }

        // A source that cannot name its workspace keeps merging on a matching raw ID.
        let merged = TokenManager.shared.dedupeOpenAIAccounts([authFixture(.codexAuth, id: "shared-id"), pluginWithoutClaim])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(TokenManager.shared.openAIWorkspaceId(for: merged[0]), "shared-id")
    }

    func testDiscoveryMergesDifferentRawIDsThatNameTheSameWorkspace() {
        let accounts = TokenManager.shared.dedupeOpenAIAccounts([
            authFixture(.codexAuth, id: "workspace", email: nil),
            authFixture(.codexLB, id: "lb-row", email: nil, externalUsageAccountId: "workspace"),
            authFixture(.openCodeMultiAuth, id: "plugin-local-id", email: nil, token: syntheticAccessToken(accountId: "workspace"))
        ])
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts.first?.accountId, "workspace")
    }

    func testWorkspaceIdentitySurvivesAnUnknownMiddleAccountInAnyOrder() {
        let personal = authFixture(.codexAuth, id: "personal")
        let team = authFixture(.opencodeAuth, id: "team")
        let unknown = authFixture(.codexLB, id: "lb-row")
        let orders = [[personal, team, unknown], [unknown, personal, team], [personal, unknown, team], [team, unknown, personal]]

        for order in orders {
            let accounts = TokenManager.shared.dedupeOpenAIAccounts(order)
            let workspaces = accounts.compactMap { TokenManager.shared.openAIWorkspaceId(for: $0) }
            XCTAssertEqual(Set(workspaces), ["personal", "team"], "workspaces must never be bridged by the unknown account")
            XCTAssertEqual(workspaces.count, Set(workspaces).count)
            XCTAssertEqual(accounts.filter { TokenManager.shared.openAIWorkspaceId(for: $0) == "personal" }.count, 1)
            XCTAssertEqual(accounts.filter { TokenManager.shared.openAIWorkspaceId(for: $0) == "team" }.count, 1)
        }
    }

    func testThreeSourcesMergeByWorkspaceInAnyInputOrder() {
        let sources = [
            authFixture(.codexAuth, id: "shared-id"),
            authFixture(.openCodeMultiAuth, id: "shared-id", token: syntheticAccessToken(accountId: "team")),
            authFixture(.codexLB, id: "shared-id", externalUsageAccountId: "team"),
            authFixture(.opencodeAuth, id: "shared-id")
        ]
        let permutations = [[0, 1, 2, 3], [3, 2, 1, 0], [1, 0, 3, 2], [2, 3, 0, 1], [1, 2, 3, 0]]

        for permutation in permutations {
            let accounts = TokenManager.shared.dedupeOpenAIAccounts(permutation.map { sources[$0] })
            let byWorkspace = Dictionary(grouping: accounts) { TokenManager.shared.openAIWorkspaceId(for: $0) }
            XCTAssertEqual(Set(byWorkspace.keys.compactMap { $0 }), ["shared-id", "team"], "\(permutation)")
            XCTAssertEqual(byWorkspace["shared-id"]?.count, 1, "\(permutation)")
            XCTAssertEqual(byWorkspace["team"]?.count, 1, "\(permutation)")
            XCTAssertEqual(byWorkspace["shared-id"]?.first?.sourceLabels.count, 2, "\(permutation)")
        }
    }

    func testMergedAccountKeepsItsWorkspaceWhenAnUnknownSourceWinsPriority() {
        let accounts = TokenManager.shared.dedupeOpenAIAccounts([
            authFixture(.opencodeAuth, id: "personal", credentialType: .apiKey),
            authFixture(.codexAuth, id: "personal"),
            authFixture(.openCodeMultiAuth, id: "team")
        ])
        let workspaces = accounts.compactMap { TokenManager.shared.openAIWorkspaceId(for: $0) }
        XCTAssertEqual(Set(workspaces), ["personal", "team"])
        XCTAssertEqual(workspaces.count, 2)
    }

    func testProviderKeepsRawIDCollisionWorkspacesSeparate() async throws {
        let accounts = [
            authFixture(.codexAuth, id: "shared-id"),
            authFixture(.codexLB, id: "shared-id", externalUsageAccountId: "team")
        ]
        let result = try await fetchAccounts(accounts, statuses: [200, 200])

        XCTAssertEqual(result.accounts?.count, 2)
    }

    func testProviderMergesTheSameWorkspaceAcrossDifferentRawIDs() async throws {
        let accounts = [
            authFixture(.codexAuth, id: "workspace", email: nil),
            authFixture(.codexLB, id: "lb-row", email: nil, externalUsageAccountId: "workspace")
        ]
        let result = try await fetchAccounts(accounts, statuses: [200, 200], usedPercent: [25, 60])

        XCTAssertEqual(result.accounts?.count, 1)
        XCTAssertEqual(result.accounts?.first?.accountId, "workspace")
    }

    private func syntheticAccessToken(accountId: String) -> String {
        func encode(_ json: String) -> String {
            Data(json.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let claims = #"{"https://api.openai.com/auth":{"chatgpt_account_id":"\#(accountId)"}}"#
        return "\(encode(#"{"alg":"none"}"#)).\(encode(claims)).synthetic-signature"
    }

    private func subscriptionKey(for account: ProviderAccountResult) -> String {
        SubscriptionSettingsManager.shared.subscriptionKey(for: .codex, accountId: account.subscriptionId)
    }

    private func authFixture(
        _ source: OpenAIAuthSource,
        id: String?,
        email: String? = "fixture@example.com",
        expiry: Date? = nil,
        refreshToken: String? = nil,
        token: String? = nil,
        externalUsageAccountId: String? = nil,
        credentialType: OpenAICredentialType = .oauthBearer
    ) -> OpenAIAuthAccount {
        let fixture: (token: String, path: String, label: String)
        switch source {
        case .opencodeAuth: fixture = ("open-token", "opencode-auth-fixture", "OpenCode")
        case .codexAuth: fixture = ("native-token", "codex-auth-fixture", "Codex")
        case .codexLB: fixture = ("lb-token", "codex-lb-fixture", "Codex LB")
        case .openCodeAnthropicAuthCodexCache: fixture = ("", "anthropic-auth-fixture", "OpenCode Anthropic Auth")
        // Real plugin tokens are JWTs whose claim carries the ChatGPT workspace ID.
        case .openCodeMultiAuth: fixture = (id.map(syntheticAccessToken(accountId:)) ?? "multi-token", "multi-auth-fixture", "OpenCode Multi Auth")
        }
        return OpenAIAuthAccount(
            accessToken: token ?? fixture.token,
            accountId: id,
            externalUsageAccountId: externalUsageAccountId,
            email: email,
            authSource: fixture.path,
            sourceLabels: [fixture.label],
            source: source,
            credentialType: credentialType,
            refreshToken: refreshToken,
            expiresAt: expiry
        )
    }

    func testFetchFailureReportsSafeHTTPAndDecodingErrors() async throws {
        let cases: [([Int], String)] = [
            ([401, 401], "OpenCode: HTTP 401; Codex: HTTP 401"),
            ([429], "OpenCode: HTTP 429"),
            ([200], "OpenCode: Invalid usage response")
        ]
        for (statuses, reason) in cases {
            do {
                _ = try await fetchNativeAccounts(statuses: statuses, validResponse: false)
                XCTFail("Expected usage fetch to fail")
            } catch {
                XCTAssertEqual(error.localizedDescription, "Provider error: All Codex account fetches failed (\(reason))")
            }
            XCTAssertEqual(CodexUsageURLProtocol.attempts.count, statuses.count)
        }
    }

    func testDoesNotRetryWhenBothNativeTokensHaveExpired() async throws {
        let expired = Date(timeIntervalSinceNow: -3600)
        try await assertNoOAuthRetry(status: 401, openCodeExpiry: expired, codexExpiry: expired)
    }

    func testDoesNotRetryWithExpiredCodexTokenAfterOpenCode401() async throws {
        try await assertNoOAuthRetry(
            status: 401,
            openCodeExpiry: Date(timeIntervalSinceNow: 3600),
            codexExpiry: Date(timeIntervalSinceNow: -3600)
        )
    }

    func testDoesNotRetryOnForbiddenOrRateLimitedResponses() async throws {
        let future = Date(timeIntervalSinceNow: 3600)
        for status in [403, 429] {
            try await assertNoOAuthRetry(status: status, openCodeExpiry: future, codexExpiry: future)
        }
    }

    func testDoesNotRetryExternalEndpointAfter401() async throws {
        let url = try XCTUnwrap(URL(string: "https://usage.example.invalid/api/codex/usage"))
        let future = Date(timeIntervalSinceNow: 3600)
        try await assertNoOAuthRetry(
            status: 401,
            openCodeExpiry: future,
            codexExpiry: future,
            mode: .external(usageURL: url)
        )
        XCTAssertEqual(CodexUsageURLProtocol.attempts.map(\.url), [url.absoluteString])
    }

    func testExternalEndpointKeepsOpenCodeCredentialAfterLocalExpiry() async throws {
        let url = try XCTUnwrap(URL(string: "https://usage.example.invalid/api/codex/usage"))
        try await assertNoOAuthRetry(
            status: 401,
            openCodeExpiry: Date(timeIntervalSinceNow: -3600),
            codexExpiry: Date(timeIntervalSinceNow: 3600),
            mode: .external(usageURL: url)
        )
        XCTAssertEqual(CodexUsageURLProtocol.attempts.map(\.url), [url.absoluteString])
    }

    private func assertNoOAuthRetry(
        status: Int,
        openCodeExpiry: Date,
        codexExpiry: Date,
        mode: CodexEndpointMode = .directChatGPT
    ) async throws {
        do {
            _ = try await fetchNativeAccounts(
                statuses: [status],
                openCodeExpiry: openCodeExpiry,
                codexExpiry: codexExpiry,
                mode: mode
            )
            XCTFail("Expected usage fetch to fail")
        } catch {
            XCTAssertEqual(
                error.localizedDescription,
                "Provider error: All Codex account fetches failed (OpenCode: HTTP \(status))"
            )
        }
        XCTAssertEqual(CodexUsageURLProtocol.attempts.map(\.token), ["Bearer open-token"])
    }

    private func fetchNativeAccounts(
        statuses: [Int],
        validResponse: Bool = true,
        openCodeExpiry: Date? = nil,
        codexExpiry: Date? = nil,
        mode: CodexEndpointMode = .directChatGPT
    ) async throws -> ProviderResult {
        let accounts = [
            authFixture(.opencodeAuth, id: "test-account", expiry: openCodeExpiry),
            authFixture(.codexAuth, id: "test-account", expiry: codexExpiry)
        ]
        return try await fetchAccounts(
            TokenManager.shared.dedupeOpenAIAccounts(accounts, endpointMode: mode),
            statuses: statuses,
            validResponse: validResponse,
            mode: mode
        )
    }

    private func fetchAccounts(
        _ accounts: [OpenAIAuthAccount],
        statuses: [Int],
        validResponse: Bool = true,
        usedPercent: [Int] = [25],
        mode: CodexEndpointMode = .directChatGPT
    ) async throws -> ProviderResult {
        CodexUsageURLProtocol.attempts = []
        CodexUsageURLProtocol.statuses = statuses
        CodexUsageURLProtocol.bodies = usedPercent.map { percent in
            Data((validResponse ? """
            {"plan_type":"plus","model_usage":[],"rate_limit":{"allowed":true,"primary_window":
             {"used_percent":\(percent),"limit_window_seconds":18000,"reset_at":1900000000}}}
            """ : "malformed response with synthetic-token and fixture@example.com").utf8)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CodexUsageURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        return try await CodexProvider(session: session).fetch(
            accounts: accounts,
            endpointConfiguration: CodexEndpointConfiguration(
                mode: mode,
                source: "fixture",
                usesOpenAIProviderBaseURL: false
            )
        )
    }

    func testSelfServiceUsagePrefersAndDeduplicatesUpstreamLimits() throws {
        let json = #"""
        {
          "limits": [
            {
              "limit_type": "requests",
              "limit_window": "168h",
              "max_value": 100,
              "current_value": 90
            }
          ],
          "upstream_limits": [
            {
              "limit_type": "requests",
              "limit_window": "5h",
              "max_value": 100,
              "current_value": 10
            },
            {
              "limit_type": "requests",
              "limit_window": "5h",
              "max_value": 100,
              "current_value": 20
            },
            {
              "limit_type": "requests",
              "limit_window": "168h",
              "max_value": 100,
              "current_value": 30
            }
          ]
        }
        """#

        let response = try JSONDecoder().decode(
            CodexProvider.SelfServiceUsageResponse.self,
            from: Data(json.utf8)
        )

        XCTAssertEqual(response.limits.count, 2)
        XCTAssertEqual(response.limits.map(\.limitWindow), ["5h", "168h"])
        XCTAssertEqual(response.limits.map(\.currentValue), [10, 30])
    }

    func testConfigAPIKeySourceLabelDoesNotUseUnknownFallback() {
        XCTAssertEqual(
            provider.sourceSummary(["OpenCode Config (API Key)"], fallback: "Unknown"),
            "OpenCode Config (API Key)"
        )
    }
    
    func testCodexFixtureDecoding() throws {
        let fixture = try loadFixture(named: "codex_response")
        
        guard let dict = fixture as? [String: Any] else {
            XCTFail("Fixture should be a dictionary")
            return
        }
        
        XCTAssertNotNil(dict["plan_type"])
        XCTAssertNotNil(dict["rate_limit"])
        
        guard let rateLimit = dict["rate_limit"] as? [String: Any] else {
            XCTFail("rate_limit should be a dictionary")
            return
        }
        
        guard let primaryWindow = rateLimit["primary_window"] as? [String: Any] else {
            XCTFail("primary_window should be a dictionary")
            return
        }
        
        let usedPercent = primaryWindow["used_percent"] as? Double
        let resetAfterSeconds = primaryWindow["reset_after_seconds"] as? Int

        guard let additionalRateLimits = dict["additional_rate_limits"] as? [[String: Any]],
              let sparkLimit = additionalRateLimits.first,
              let sparkLimitName = sparkLimit["limit_name"] as? String,
              let sparkRateLimit = sparkLimit["rate_limit"] as? [String: Any],
              let sparkPrimary = sparkRateLimit["primary_window"] as? [String: Any],
              let sparkSecondary = sparkRateLimit["secondary_window"] as? [String: Any] else {
            XCTFail("additional_rate_limits[0].rate_limit.{primary_window,secondary_window} should exist")
            return
        }

        let sparkUsedPercent = sparkPrimary["used_percent"] as? Double ?? (sparkPrimary["used_percent"] as? Int).flatMap { Double($0) }
        let sparkResetAfterSeconds = sparkPrimary["reset_after_seconds"] as? Int
        let sparkSecondaryUsedPercent = sparkSecondary["used_percent"] as? Double ?? (sparkSecondary["used_percent"] as? Int).flatMap { Double($0) }
        let sparkSecondaryResetAfterSeconds = sparkSecondary["reset_after_seconds"] as? Int
        
        XCTAssertNotNil(usedPercent)
        XCTAssertNotNil(resetAfterSeconds)
        XCTAssertEqual(usedPercent, 9.0)
        XCTAssertEqual(resetAfterSeconds, 7252)
        XCTAssertEqual(sparkLimitName, "GPT-5.3-Codex-Spark")
        XCTAssertNotNil(sparkUsedPercent)
        XCTAssertNotNil(sparkResetAfterSeconds)
        XCTAssertEqual(sparkUsedPercent, 16.0)
        XCTAssertEqual(sparkResetAfterSeconds, 16711)
        XCTAssertNotNil(sparkSecondaryUsedPercent)
        XCTAssertNotNil(sparkSecondaryResetAfterSeconds)
        XCTAssertEqual(sparkSecondaryUsedPercent, 5.0)
        XCTAssertEqual(sparkSecondaryResetAfterSeconds, 603511)
    }
    
    func testProviderUsageQuotaBasedModel() {
        let usage = ProviderUsage.quotaBased(remaining: 91, entitlement: 100, overagePermitted: false)
        
        XCTAssertEqual(usage.usagePercentage, 9.0)
        XCTAssertTrue(usage.isWithinLimit)
        XCTAssertEqual(usage.remainingQuota, 91)
        XCTAssertEqual(usage.totalEntitlement, 100)
        XCTAssertNil(usage.resetTime)
    }
    
    func testProviderUsageStatusMessage() {
        let usage = ProviderUsage.quotaBased(remaining: 91, entitlement: 100, overagePermitted: false)
        
        let message = usage.statusMessage
        XCTAssertTrue(message.contains("91"))
        XCTAssertTrue(message.contains("remaining"))
    }
    
    // MARK: - CodexAuth Struct Decoding Tests

    /// Verify that ~/.codex/auth.json native format with tokens and null API key can be parsed
    func testCodexNativeAuthDecoding() throws {
        let json = """
        {
            "OPENAI_API_KEY": null,
            "tokens": {
                "access_token": "test-access-token",
                "account_id": "test-account-id",
                "id_token": "test-id-token",
                "refresh_token": "test-refresh-token"
            },
            "last_refresh": "2026-01-28T13:20:36.123Z"
        }
        """
        let data = json.data(using: .utf8)!
        let auth = try JSONDecoder().decode(CodexAuth.self, from: data)
        XCTAssertEqual(auth.tokens?.accessToken, "test-access-token")
        XCTAssertEqual(auth.tokens?.accountId, "test-account-id")
        XCTAssertEqual(auth.tokens?.idToken, "test-id-token")
        XCTAssertEqual(auth.tokens?.refreshToken, "test-refresh-token")
        XCTAssertEqual(auth.lastRefresh, "2026-01-28T13:20:36.123Z")
        XCTAssertNil(auth.openaiAPIKey)
    }

    /// Verify that CodexAuth correctly parses when OPENAI_API_KEY is set (non-null)
    func testCodexNativeAuthWithAPIKey() throws {
        let json = """
        {
            "OPENAI_API_KEY": "sk-test-key",
            "tokens": {
                "access_token": "test-access-token",
                "account_id": "test-account-id",
                "id_token": "test-id-token",
                "refresh_token": "test-refresh-token"
            },
            "last_refresh": "2026-01-28T13:20:36.123Z"
        }
        """
        let data = json.data(using: .utf8)!
        let auth = try JSONDecoder().decode(CodexAuth.self, from: data)
        XCTAssertEqual(auth.openaiAPIKey, "sk-test-key")
        XCTAssertEqual(auth.tokens?.accessToken, "test-access-token")
    }

    /// Verify that CodexAuth can parse with only the minimal required fields (tokens with access_token and account_id)
    func testCodexNativeAuthMinimalFields() throws {
        let json = """
        {
            "tokens": {
                "access_token": "test-token",
                "account_id": "test-id"
            }
        }
        """
        let data = json.data(using: .utf8)!
        let auth = try JSONDecoder().decode(CodexAuth.self, from: data)
        XCTAssertEqual(auth.tokens?.accessToken, "test-token")
        XCTAssertEqual(auth.tokens?.accountId, "test-id")
        XCTAssertNil(auth.tokens?.idToken)
        XCTAssertNil(auth.tokens?.refreshToken)
        XCTAssertNil(auth.openaiAPIKey)
        XCTAssertNil(auth.lastRefresh)
    }

    /// Verify that CodexAuth handles empty tokens object gracefully
    func testCodexNativeAuthEmptyTokens() throws {
        let json = """
        {
            "tokens": {}
        }
        """
        let data = json.data(using: .utf8)!
        let auth = try JSONDecoder().decode(CodexAuth.self, from: data)
        XCTAssertNil(auth.tokens?.accessToken)
        XCTAssertNil(auth.tokens?.accountId)
    }

    /// Verify that CodexAuth handles missing tokens key (no tokens at all)
    func testCodexNativeAuthNoTokens() throws {
        let json = """
        {
            "OPENAI_API_KEY": "sk-only-key"
        }
        """
        let data = json.data(using: .utf8)!
        let auth = try JSONDecoder().decode(CodexAuth.self, from: data)
        XCTAssertNil(auth.tokens)
        XCTAssertEqual(auth.openaiAPIKey, "sk-only-key")
    }

    func testCodexUsageURLUsesSelfServiceEndpointForExternalAPIKey() throws {
        let account = OpenAIAuthAccount(
            accessToken: "sk-clb-test",
            accountId: nil,
            externalUsageAccountId: nil,
            email: nil,
            authSource: "auth.json",
            sourceLabels: ["OpenCode (API Key)"],
            source: .opencodeAuth,
            credentialType: .apiKey
        )
        let configuration = CodexEndpointConfiguration(
            mode: .external(usageURL: URL(string: "https://codex.example.com/api/codex/usage")!),
            source: "test",
            usesOpenAIProviderBaseURL: true
        )

        let url = try provider.codexUsageURL(for: configuration, account: account)

        XCTAssertEqual(url.absoluteString, "https://codex.example.com/v1/usage")
    }

    func testCodexUsageURLPreservesURLPrefixForSelfServiceEndpoint() throws {
        let account = OpenAIAuthAccount(
            accessToken: "sk-clb-test",
            accountId: nil,
            externalUsageAccountId: nil,
            email: nil,
            authSource: "auth.json",
            sourceLabels: ["OpenCode (API Key)"],
            source: .opencodeAuth,
            credentialType: .apiKey
        )
        let configuration = CodexEndpointConfiguration(
            mode: .external(usageURL: URL(string: "https://codex.example.com/proxy/api/codex/usage")!),
            source: "test",
            usesOpenAIProviderBaseURL: false
        )

        let url = try provider.codexUsageURL(for: configuration, account: account)

        XCTAssertEqual(url.absoluteString, "https://codex.example.com/proxy/v1/usage")
    }

    func testCodexUsageURLDoesNotDoubleInjectV1ForAlreadyVersionedPath() throws {
        let account = OpenAIAuthAccount(
            accessToken: "sk-clb-test",
            accountId: nil,
            externalUsageAccountId: nil,
            email: nil,
            authSource: "auth.json",
            sourceLabels: ["OpenCode (API Key)"],
            source: .opencodeAuth,
            credentialType: .apiKey
        )
        // URL whose path ends in /v1/usage but has an extra prefix segment.
        // The old code would strip just "/usage" and append "/v1/usage", producing
        // the incorrect "/api/v1/v1/usage". The fix preserves the path as-is because
        // it already terminates with /v1/usage.
        let configuration = CodexEndpointConfiguration(
            mode: .external(usageURL: URL(string: "https://codex.example.com/api/v1/usage")!),
            source: "test",
            usesOpenAIProviderBaseURL: true
        )

        let url = try provider.codexUsageURL(for: configuration, account: account)

        XCTAssertEqual(url.absoluteString, "https://codex.example.com/api/v1/usage")
        XCTAssertFalse(url.path.contains("/v1/v1"), "Path must not contain a double /v1 injection")
    }

    func testCodexUsageURLPreservesAlreadySelfServiceEndpoint() throws {
        let account = OpenAIAuthAccount(
            accessToken: "sk-clb-test",
            accountId: nil,
            externalUsageAccountId: nil,
            email: nil,
            authSource: "auth.json",
            sourceLabels: ["OpenCode (API Key)"],
            source: .opencodeAuth,
            credentialType: .apiKey
        )
        let configuration = CodexEndpointConfiguration(
            mode: .external(usageURL: URL(string: "https://codex.example.com/v1/usage")!),
            source: "test",
            usesOpenAIProviderBaseURL: true
        )

        let url = try provider.codexUsageURL(for: configuration, account: account)

        XCTAssertEqual(url.absoluteString, "https://codex.example.com/v1/usage")
    }

    func testCodexUsageURLRejectsDirectChatGPTModeForAPIKey() {
        let account = OpenAIAuthAccount(
            accessToken: "sk-clb-test",
            accountId: nil,
            externalUsageAccountId: nil,
            email: nil,
            authSource: "auth.json",
            sourceLabels: ["OpenCode (API Key)"],
            source: .opencodeAuth,
            credentialType: .apiKey
        )
        let configuration = CodexEndpointConfiguration(
            mode: .directChatGPT,
            source: "test",
            usesOpenAIProviderBaseURL: false
        )

        XCTAssertThrowsError(try provider.codexUsageURL(for: configuration, account: account)) { error in
            guard case let ProviderError.authenticationFailed(message) = error else {
                return XCTFail("Expected authenticationFailed, got \(error)")
            }
            XCTAssertEqual(message, "Codex API key requires an external codex-lb endpoint")
        }
    }

    func testCodexRequestAccountIDOmittedForAPIKeySelfService() {
        let account = OpenAIAuthAccount(
            accessToken: "sk-clb-test",
            accountId: "should-not-be-used",
            externalUsageAccountId: "chatgpt-account-id",
            email: nil,
            authSource: "auth.json",
            sourceLabels: ["OpenCode (API Key)"],
            source: .opencodeAuth,
            credentialType: .apiKey
        )

        let accountID = provider.codexRequestAccountID(
            for: account,
            endpointMode: .external(usageURL: URL(string: "https://codex.example.com/api/codex/usage")!)
        )

        XCTAssertNil(accountID)
    }

    func testDecodeUsagePayloadMapsSelfServiceLimitsToCodexWindows() throws {
        let json = """
        {
          "request_count": 321,
          "total_tokens": 654321,
          "cached_input_tokens": 12345,
          "total_cost_usd": 11.75,
          "limits": [
            {
              "limit_type": "requests",
              "limit_window": "5h",
              "max_value": 200,
              "current_value": 50,
              "remaining_value": 150,
              "model_filter": null,
              "reset_at": "2026-04-02T12:00:00Z"
            },
            {
              "limit_type": "requests",
              "limit_window": "7d",
              "max_value": 1000,
              "current_value": 300,
              "remaining_value": 700,
              "model_filter": null,
              "reset_at": "2026-04-09T12:00:00Z"
            },
            {
              "limit_type": "requests",
              "limit_window": "5h",
              "max_value": 400,
              "current_value": 40,
              "remaining_value": 360,
              "model_filter": "gpt-5.3-codex-spark",
              "reset_at": "2026-04-02T13:00:00Z"
            },
            {
              "limit_type": "requests",
              "limit_window": "7d",
              "max_value": 1400,
              "current_value": 140,
              "remaining_value": 1260,
              "model_filter": "gpt-5.3-codex-spark",
              "reset_at": "2026-04-09T13:00:00Z"
            }
          ]
        }
        """
        let account = OpenAIAuthAccount(
            accessToken: "sk-clb-test",
            accountId: nil,
            externalUsageAccountId: nil,
            email: "user@example.com",
            authSource: "auth.json",
            sourceLabels: ["OpenCode (API Key)"],
            source: .opencodeAuth,
            credentialType: .apiKey
        )
        let configuration = CodexEndpointConfiguration(
            mode: .external(usageURL: URL(string: "https://codex.example.com/api/codex/usage")!),
            source: "test",
            usesOpenAIProviderBaseURL: true
        )

        let payload = try provider.decodeUsagePayload(
            data: XCTUnwrap(json.data(using: .utf8)),
            account: account,
            endpointConfiguration: configuration
        )

        XCTAssertEqual(payload.usage.usagePercentage, 25.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(payload.details.dailyUsage), 25.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(payload.details.secondaryUsage), 30.0, accuracy: 0.001)
        XCTAssertEqual(payload.details.codexPrimaryWindowLabel, "5h")
        XCTAssertEqual(payload.details.codexSecondaryWindowLabel, "Weekly")
        XCTAssertEqual(payload.details.codexPrimaryWindowHours, 5)
        XCTAssertEqual(payload.details.codexSecondaryWindowHours, 168)
        XCTAssertEqual(try XCTUnwrap(payload.details.sparkUsage), 10.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(payload.details.sparkSecondaryUsage), 10.0, accuracy: 0.001)
        XCTAssertEqual(payload.details.sparkWindowLabel, "Gpt 5.3 Codex Spark")
        XCTAssertEqual(payload.details.sparkPrimaryWindowLabel, "5h")
        XCTAssertEqual(payload.details.sparkSecondaryWindowLabel, "Weekly")
        XCTAssertEqual(try XCTUnwrap(payload.details.monthlyCost), 11.75, accuracy: 0.001)
    }

    func testDecodeUsagePayloadDerivesStandardWindowLabelsFromLimitSeconds() throws {
        let json = """
        {
          "plan_type": "plus",
          "rate_limit": {
            "primary_window": {
              "used_percent": 20,
              "limit_window_seconds": 21600,
              "reset_after_seconds": 3600
            },
            "secondary_window": {
              "used_percent": 35,
              "limit_window_seconds": 1209600,
              "reset_after_seconds": 86400
            },
            "spark_primary_window": {
              "used_percent": 10,
              "limit_window_seconds": 43200,
              "reset_after_seconds": 1800
            },
            "spark_secondary_window": {
              "used_percent": 12,
              "limit_window_seconds": 2419200,
              "reset_after_seconds": 7200
            }
          }
        }
        """
        let account = OpenAIAuthAccount(
            accessToken: "oauth-token",
            accountId: "account-id",
            externalUsageAccountId: nil,
            email: "user@example.com",
            authSource: "auth.json",
            sourceLabels: ["Codex Auth"],
            source: .codexAuth,
            credentialType: .oauthBearer
        )
        let configuration = CodexEndpointConfiguration(
            mode: .directChatGPT,
            source: "test",
            usesOpenAIProviderBaseURL: false
        )

        let payload = try provider.decodeUsagePayload(
            data: XCTUnwrap(json.data(using: .utf8)),
            account: account,
            endpointConfiguration: configuration
        )

        XCTAssertEqual(payload.details.codexPrimaryWindowLabel, "6h")
        XCTAssertEqual(payload.details.codexPrimaryWindowHours, 6)
        XCTAssertEqual(payload.details.codexSecondaryWindowLabel, "336h")
        XCTAssertEqual(payload.details.codexSecondaryWindowHours, 336)
        XCTAssertEqual(payload.details.sparkPrimaryWindowLabel, "12h")
        XCTAssertEqual(payload.details.sparkPrimaryWindowHours, 12)
        XCTAssertEqual(payload.details.sparkSecondaryWindowLabel, "672h")
        XCTAssertEqual(payload.details.sparkSecondaryWindowHours, 672)
    }

    func testDecodeUsagePayloadLabelsThirtyDayWindowAsMonthly() throws {
        let json = """
        {
          "plan_type": "plus",
          "rate_limit": {
            "primary_window": {
              "used_percent": 12,
              "limit_window_seconds": 18000,
              "reset_after_seconds": 3600
            },
            "secondary_window": {
              "used_percent": 35,
              "limit_window_seconds": 2592000,
              "reset_after_seconds": 86400
            }
          }
        }
        """
        let account = OpenAIAuthAccount(
            accessToken: "oauth-token",
            accountId: "account-id",
            externalUsageAccountId: nil,
            email: "user@example.com",
            authSource: "auth.json",
            sourceLabels: ["Codex Auth"],
            source: .codexAuth,
            credentialType: .oauthBearer
        )
        let configuration = CodexEndpointConfiguration(
            mode: .directChatGPT,
            source: "test",
            usesOpenAIProviderBaseURL: false
        )

        let payload = try provider.decodeUsagePayload(
            data: XCTUnwrap(json.data(using: .utf8)),
            account: account,
            endpointConfiguration: configuration
        )

        XCTAssertEqual(payload.details.codexSecondaryWindowLabel, "Monthly")
        XCTAssertEqual(payload.details.codexSecondaryWindowHours, 720)
    }

    func testDecodeUsagePayloadLabelsTwentyNineDayWindowInHours() throws {
        let json = """
        {
          "plan_type": "plus",
          "rate_limit": {
            "primary_window": {
              "used_percent": 12,
              "limit_window_seconds": 18000,
              "reset_after_seconds": 3600
            },
            "secondary_window": {
              "used_percent": 35,
              "limit_window_seconds": 2505600,
              "reset_after_seconds": 86400
            }
          }
        }
        """
        let account = OpenAIAuthAccount(
            accessToken: "oauth-token",
            accountId: "account-id",
            externalUsageAccountId: nil,
            email: "user@example.com",
            authSource: "auth.json",
            sourceLabels: ["Codex Auth"],
            source: .codexAuth,
            credentialType: .oauthBearer
        )
        let configuration = CodexEndpointConfiguration(
            mode: .directChatGPT,
            source: "test",
            usesOpenAIProviderBaseURL: false
        )

        let payload = try provider.decodeUsagePayload(
            data: XCTUnwrap(json.data(using: .utf8)),
            account: account,
            endpointConfiguration: configuration
        )

        XCTAssertEqual(payload.details.codexSecondaryWindowLabel, "696h")
        XCTAssertEqual(payload.details.codexSecondaryWindowHours, 696)
    }

    func testDecodeUsagePayloadThrowsWhenRateLimitHasNoBaseWindow() throws {
        let json = """
        {
          "plan_type": "plus",
          "rate_limit": {
            "primary_window_spark": {
              "used_percent": 5,
              "limit_window_seconds": 18000
            }
          }
        }
        """
        let account = OpenAIAuthAccount(
            accessToken: "oauth-token",
            accountId: "account-id",
            externalUsageAccountId: nil,
            email: "user@example.com",
            authSource: "auth.json",
            sourceLabels: ["Codex Auth"],
            source: .codexAuth,
            credentialType: .oauthBearer
        )
        let configuration = CodexEndpointConfiguration(
            mode: .directChatGPT,
            source: "test",
            usesOpenAIProviderBaseURL: false
        )

        XCTAssertThrowsError(
            try provider.decodeUsagePayload(
                data: XCTUnwrap(json.data(using: .utf8)),
                account: account,
                endpointConfiguration: configuration
            )
        ) { error in
            guard case ProviderError.decodingError(let message) = error else {
                return XCTFail("Expected decodingError, got \(error)")
            }
            XCTAssertEqual(message, "Missing rate-limit window")
        }
    }

    func testDecodeUsagePayloadHandlesMissingLimitsKeyGracefully() throws {
        let json = """
        {
          "request_count": 100,
          "total_cost_usd": 5.0
        }
        """
        let account = OpenAIAuthAccount(
            accessToken: "sk-clb-test",
            accountId: nil,
            externalUsageAccountId: nil,
            email: "user@example.com",
            authSource: "auth.json",
            sourceLabels: ["OpenCode (API Key)"],
            source: .opencodeAuth,
            credentialType: .apiKey
        )
        let configuration = CodexEndpointConfiguration(
            mode: .external(usageURL: URL(string: "https://codex.example.com/api/codex/usage")!),
            source: "test",
            usesOpenAIProviderBaseURL: true
        )

        let payload = try provider.decodeUsagePayload(
            data: XCTUnwrap(json.data(using: .utf8)),
            account: account,
            endpointConfiguration: configuration
        )

        // No limits → no used percentage; provider shows 0% used (100 remaining)
        XCTAssertEqual(payload.usage.remainingQuota, 100)
        XCTAssertEqual(try XCTUnwrap(payload.details.monthlyCost), 5.0, accuracy: 0.001)
    }

    private func loadFixture(named: String) throws -> Any {
        let testBundle = Bundle(for: type(of: self))
        
        guard let url = testBundle.url(forResource: named, withExtension: "json") else {
            throw NSError(domain: "FixtureError", code: 1, userInfo: [NSLocalizedDescriptionKey: "Fixture file not found: \(named)"])
        }
        
        let data = try Data(contentsOf: url)
        let json = try JSONSerialization.jsonObject(with: data, options: [])
        return json
    }
}

private final class CodexUsageURLProtocol: URLProtocol {
    static var attempts: [(token: String?, accountID: String?, url: String?, method: String?)] = []
    static var statuses: [Int] = []
    static var bodies: [Data] = []

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let index = Self.attempts.count
        let status = Self.statuses.dropFirst(index).first ?? 500
        let body = Self.bodies.dropFirst(index).first ?? Self.bodies.first ?? Data()
        Self.attempts.append((
            request.value(forHTTPHeaderField: "Authorization"),
            request.value(forHTTPHeaderField: "ChatGPT-Account-Id"),
            request.url?.absoluteString,
            request.httpMethod
        ))
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
