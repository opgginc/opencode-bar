import XCTest
@testable import OpenCode_Bar

final class CLIFormatterTests: XCTestCase {
    
    // MARK: - ProviderIdentifier rawValue Tests
    
    func testProviderIdentifierRawValues() {
        XCTAssertEqual(ProviderIdentifier.openRouter.rawValue, "openrouter")
        XCTAssertEqual(ProviderIdentifier.openCodeZen.rawValue, "opencode_zen")
        XCTAssertEqual(ProviderIdentifier.geminiCLI.rawValue, "gemini_cli")
        XCTAssertEqual(ProviderIdentifier.claude.rawValue, "claude")
        XCTAssertEqual(ProviderIdentifier.codex.rawValue, "codex")
        XCTAssertEqual(ProviderIdentifier.kimi.rawValue, "kimi")
        XCTAssertEqual(ProviderIdentifier.minimaxCodingPlan.rawValue, "minimax_coding_plan")
        XCTAssertEqual(ProviderIdentifier.antigravity.rawValue, "antigravity")
        XCTAssertEqual(ProviderIdentifier.copilot.rawValue, "copilot")
        XCTAssertEqual(ProviderIdentifier.nanoGpt.rawValue, "nano_gpt")
    }
    
    func testProviderIdentifierDisplayNames() {
        XCTAssertEqual(ProviderIdentifier.openRouter.displayName, "OpenRouter")
        XCTAssertEqual(ProviderIdentifier.openCodeZen.displayName, "OpenCode Zen")
        XCTAssertEqual(ProviderIdentifier.geminiCLI.displayName, "Gemini CLI")
        XCTAssertEqual(ProviderIdentifier.claude.displayName, "Claude")
        XCTAssertEqual(ProviderIdentifier.kimi.displayName, "Kimi for Coding")
        XCTAssertEqual(ProviderIdentifier.minimaxCodingPlan.displayName, "MiniMax Coding Plan")
        XCTAssertEqual(ProviderIdentifier.nanoGpt.displayName, "Nano-GPT")
    }
    
    // MARK: - ProviderUsage Tests
    
    func testPayAsYouGoUsagePercentage() {
        let usage = ProviderUsage.payAsYouGo(utilization: 50.0, cost: 10.0, resetsAt: nil)
        XCTAssertEqual(usage.usagePercentage, 50.0)
    }
    
    func testQuotaBasedUsagePercentage() {
        let usage = ProviderUsage.quotaBased(remaining: 30, entitlement: 100, overagePermitted: false)
        XCTAssertEqual(usage.usagePercentage, 70.0)
    }
    
    func testQuotaBasedZeroEntitlement() {
        let usage = ProviderUsage.quotaBased(remaining: 0, entitlement: 0, overagePermitted: false)
        XCTAssertEqual(usage.usagePercentage, 0.0)
    }
    
    func testQuotaBasedOverage() {
        let usage = ProviderUsage.quotaBased(remaining: -10, entitlement: 100, overagePermitted: true)
        XCTAssertEqual(usage.usagePercentage, 110.0, accuracy: 0.000_001)
    }
    
    // MARK: - ProviderUsage Limit Tests
    
    func testPayAsYouGoIsWithinLimit() {
        let withinLimit = ProviderUsage.payAsYouGo(utilization: 50.0, cost: nil, resetsAt: nil)
        XCTAssertTrue(withinLimit.isWithinLimit)
        
        let atLimit = ProviderUsage.payAsYouGo(utilization: 100.0, cost: nil, resetsAt: nil)
        XCTAssertTrue(atLimit.isWithinLimit)
        
        let overLimit = ProviderUsage.payAsYouGo(utilization: 150.0, cost: nil, resetsAt: nil)
        XCTAssertFalse(overLimit.isWithinLimit)
    }
    
    func testQuotaBasedIsWithinLimit() {
        let withinLimit = ProviderUsage.quotaBased(remaining: 50, entitlement: 100, overagePermitted: false)
        XCTAssertTrue(withinLimit.isWithinLimit)
        
        let atLimit = ProviderUsage.quotaBased(remaining: 0, entitlement: 100, overagePermitted: false)
        XCTAssertTrue(atLimit.isWithinLimit)
        
        let overLimit = ProviderUsage.quotaBased(remaining: -10, entitlement: 100, overagePermitted: false)
        XCTAssertFalse(overLimit.isWithinLimit)
    }
    
    // MARK: - GeminiAccountQuota Tests
    
    func testGeminiAccountQuotaCreation() {
        let resetDate = ISO8601DateFormatter().date(from: "2026-01-30T17:05:02Z")
        let modelResetTimes: [String: Date] = [
            "gemini-2.5-pro": resetDate!,
            "gemini-2.5-flash": resetDate!
        ]
        let account = GeminiAccountQuota(
            accountIndex: 0,
            email: "test@example.com",
            accountId: "gemini-sub-123",
            remainingPercentage: 85.0,
            modelBreakdown: ["gemini-2.5-pro": 80.0, "gemini-2.5-flash": 90.0],
            authSource: "~/.config/opencode/antigravity-accounts.json",
            earliestReset: resetDate,
            modelResetTimes: modelResetTimes
        )
        
        XCTAssertEqual(account.accountIndex, 0)
        XCTAssertEqual(account.email, "test@example.com")
        XCTAssertEqual(account.accountId, "gemini-sub-123")
        XCTAssertEqual(account.remainingPercentage, 85.0)
        XCTAssertEqual(account.modelBreakdown["gemini-2.5-pro"], 80.0)
        XCTAssertEqual(account.modelBreakdown["gemini-2.5-flash"], 90.0)
        XCTAssertEqual(account.earliestReset, resetDate)
        XCTAssertEqual(account.modelResetTimes["gemini-2.5-pro"], resetDate)
        XCTAssertEqual(account.modelResetTimes["gemini-2.5-flash"], resetDate)
    }
    
    func testGeminiAccountQuotaCodable() throws {
        let resetDate = ISO8601DateFormatter().date(from: "2026-01-30T17:05:02Z")
        let modelResetTimes: [String: Date] = ["gemini-2.5-pro": resetDate!]
        let original = GeminiAccountQuota(
            accountIndex: 1,
            email: "user@company.com",
            accountId: "gemini-sub-456",
            remainingPercentage: 100.0,
            modelBreakdown: ["gemini-2.5-pro": 100.0],
            authSource: "test",
            earliestReset: resetDate,
            modelResetTimes: modelResetTimes
        )
        
        let encoder = JSONEncoder()
        let data = try encoder.encode(original)
        
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(GeminiAccountQuota.self, from: data)
        
        XCTAssertEqual(decoded.accountIndex, original.accountIndex)
        XCTAssertEqual(decoded.email, original.email)
        XCTAssertEqual(decoded.accountId, original.accountId)
        XCTAssertEqual(decoded.remainingPercentage, original.remainingPercentage)
        XCTAssertEqual(decoded.modelBreakdown, original.modelBreakdown)
        XCTAssertEqual(decoded.earliestReset, original.earliestReset)
        XCTAssertEqual(decoded.modelResetTimes, original.modelResetTimes)
    }
    
    // MARK: - DetailedUsage with GeminiAccounts Tests
    
    func testDetailedUsageWithGeminiAccounts() {
        let accounts = [
            GeminiAccountQuota(accountIndex: 0, email: "a@test.com", remainingPercentage: 100, modelBreakdown: [:], authSource: "test", earliestReset: nil, modelResetTimes: [:]),
            GeminiAccountQuota(accountIndex: 1, email: "b@test.com", remainingPercentage: 50, modelBreakdown: [:], authSource: "test", earliestReset: nil, modelResetTimes: [:])
        ]
        
        let details = DetailedUsage(geminiAccounts: accounts)
        
        XCTAssertNotNil(details.geminiAccounts)
        XCTAssertEqual(details.geminiAccounts?.count, 2)
        XCTAssertEqual(details.geminiAccounts?[0].email, "a@test.com")
        XCTAssertEqual(details.geminiAccounts?[1].email, "b@test.com")
    }
    
    // MARK: - ProviderResult Tests
    
    func testProviderResultPayAsYouGo() {
        let usage = ProviderUsage.payAsYouGo(utilization: 0, cost: 37.42, resetsAt: nil)
        let result = ProviderResult(usage: usage, details: nil)
        
        switch result.usage {
        case .payAsYouGo(_, let cost, _):
            XCTAssertEqual(cost, 37.42)
        case .quotaBased:
            XCTFail("Expected payAsYouGo")
        }
    }
    
    func testProviderResultQuotaBased() {
        let usage = ProviderUsage.quotaBased(remaining: 77, entitlement: 100, overagePermitted: false)
        let result = ProviderResult(usage: usage, details: nil)
        
        switch result.usage {
        case .payAsYouGo:
            XCTFail("Expected quotaBased")
        case .quotaBased(let remaining, let entitlement, let overagePermitted):
            XCTAssertEqual(remaining, 77)
            XCTAssertEqual(entitlement, 100)
            XCTAssertFalse(overagePermitted)
        }
    }
    
    func testProviderResultWithGeminiDetails() {
        let accounts = [
            GeminiAccountQuota(accountIndex: 0, email: "user1@gmail.com", remainingPercentage: 100, modelBreakdown: [:], authSource: "test", earliestReset: nil, modelResetTimes: [:]),
            GeminiAccountQuota(accountIndex: 1, email: "user2@company.com", remainingPercentage: 85, modelBreakdown: [:], authSource: "test", earliestReset: nil, modelResetTimes: [:])
        ]
        let details = DetailedUsage(geminiAccounts: accounts)
        let usage = ProviderUsage.quotaBased(remaining: 85, entitlement: 100, overagePermitted: false)
        let result = ProviderResult(usage: usage, details: details)
        
        XCTAssertNotNil(result.details?.geminiAccounts)
        XCTAssertEqual(result.details?.geminiAccounts?.count, 2)
    }

    // MARK: - TableFormatter Tests

    // MARK: Single-account separator width

    /// The separator line must be exactly providerWidth + typeWidth(15) + usageWidth(10) + metricsWidth + 6
    /// for a single provider result.
    func testTableFormatterSeparatorWidthSingleAccount() {
        let usage = ProviderUsage.quotaBased(remaining: 50, entitlement: 100, overagePermitted: false)
        let result = ProviderResult(usage: usage, details: nil)
        let output = TableFormatter.format([.claude: result])

        let lines = output.components(separatedBy: "\n")
        // Line 0 = header, line 1 = separator
        guard lines.count >= 2 else {
            XCTFail("Expected at least 2 lines in table output")
            return
        }
        let header = lines[0]
        let separator = lines[1]

        XCTAssertGreaterThanOrEqual(separator.count, header.count,
                                    "Separator width (\(separator.count)) must be >= header width (\(header.count))")
        // Separator must consist solely of the box-drawing character ─
        XCTAssertTrue(separator.unicodeScalars.allSatisfy { $0.value == 0x2500 },
                      "Separator must contain only ─ characters")
    }

    // MARK: Multi-account separator width grows with metrics content

    /// When a generic multi-account result has long auth-source labels the separator
    /// must be wide enough to accommodate the longest metrics string.
    func testTableFormatterSeparatorWidthGrowsForLongAuthSource() {
        let longAuthSource = "Browser Cookies (Chrome/Brave/Arc/Edge)"
        let accountDetails = DetailedUsage(authSource: longAuthSource)
        let account = ProviderAccountResult(
            accountIndex: 0,
            accountId: "user1",
            usage: .quotaBased(remaining: 900, entitlement: 1500, overagePermitted: true),
            details: accountDetails
        )
        let aggregateUsage = ProviderUsage.quotaBased(remaining: 900, entitlement: 1500, overagePermitted: true)
        let dummyAccount = ProviderAccountResult(
            accountIndex: 1,
            accountId: "other",
            usage: .quotaBased(remaining: 50, entitlement: 200, overagePermitted: false),
            details: nil
        )
        let result = ProviderResult(usage: aggregateUsage, details: nil, accounts: [account, dummyAccount])

        let output = TableFormatter.format([.copilot: result])
        let lines = output.components(separatedBy: "\n")
        guard lines.count >= 2 else {
            XCTFail("Expected at least 2 lines in table output")
            return
        }

        let separator = lines[1]
        let dataRows = lines.dropFirst(2).filter { !$0.isEmpty }
        guard let dataRow = dataRows.first else {
            XCTFail("Expected at least one data row")
            return
        }
        XCTAssertTrue(dataRow.contains("[\(longAuthSource)]"),
                      "Data row should contain the auth source label verbatim")
        XCTAssertGreaterThanOrEqual(separator.count, dataRow.count,
                                    "Separator must be wide enough to span the longest data row")
    }

    // MARK: accountLabel – accountId vs. fallback index

    /// When an account has an `accountId`, the label uses it; otherwise #N index is used.
    func testTableFormatterAccountLabelUsesAccountId() {
        let accountWithId = ProviderAccountResult(
            accountIndex: 0,
            accountId: "alice",
            usage: .quotaBased(remaining: 500, entitlement: 1500, overagePermitted: false),
            details: nil
        )
        let accountWithoutId = ProviderAccountResult(
            accountIndex: 1,
            accountId: nil,
            usage: .quotaBased(remaining: 800, entitlement: 1500, overagePermitted: false),
            details: nil
        )
        let aggregateUsage = ProviderUsage.quotaBased(remaining: 500, entitlement: 1500, overagePermitted: false)
        let result = ProviderResult(usage: aggregateUsage, details: nil, accounts: [accountWithId, accountWithoutId])

        let output = TableFormatter.format([.copilot: result])

        // Account with ID should appear as "Copilot (alice)"
        XCTAssertTrue(output.contains("Copilot (alice)"),
                      "Row for account with accountId should use the id: got\n\(output)")
        // Account without ID should fall back to "Copilot (#2)"
        XCTAssertTrue(output.contains("Copilot (#2)"),
                      "Row for account without accountId should use #N index: got\n\(output)")
    }

    // MARK: shortenAuthSource – file paths are shortened, non-paths pass through

    func testTableFormatterShortenAuthSourceAbsolutePath() {
        let absPath = "/Users/alice/.config/some-tool/credentials.json"
        let accountDetails = DetailedUsage(authSource: absPath)
        let dummyAccount = ProviderAccountResult(
            accountIndex: 1,
            accountId: "other",
            usage: .quotaBased(remaining: 50, entitlement: 200, overagePermitted: false),
            details: nil
        )
        let account = ProviderAccountResult(
            accountIndex: 0,
            accountId: "alice",
            usage: .quotaBased(remaining: 100, entitlement: 200, overagePermitted: false),
            details: accountDetails
        )
        let result = ProviderResult(
            usage: .quotaBased(remaining: 100, entitlement: 200, overagePermitted: false),
            details: nil,
            accounts: [account, dummyAccount]
        )
        let output = TableFormatter.format([.copilot: result])

        // Full path should NOT appear; just the filename should
        XCTAssertFalse(output.contains(absPath),
                       "Full absolute path should be shortened in table output")
        XCTAssertTrue(output.contains("[credentials.json]"),
                      "Only the filename component should appear in table output: got\n\(output)")
    }

    func testTableFormatterShortenAuthSourceTildePath() {
        let tildePath = "~/.local/share/opencode/auth.json"
        let accountDetails = DetailedUsage(authSource: tildePath)
        let dummyAccount = ProviderAccountResult(
            accountIndex: 1,
            accountId: "other",
            usage: .quotaBased(remaining: 50, entitlement: 200, overagePermitted: false),
            details: nil
        )
        let account = ProviderAccountResult(
            accountIndex: 0,
            accountId: "bob",
            usage: .quotaBased(remaining: 300, entitlement: 1000, overagePermitted: false),
            details: accountDetails
        )
        let result = ProviderResult(
            usage: .quotaBased(remaining: 300, entitlement: 1000, overagePermitted: false),
            details: nil,
            accounts: [account, dummyAccount]
        )
        let output = TableFormatter.format([.copilot: result])

        XCTAssertFalse(output.contains(tildePath),
                       "Tilde path should be shortened in table output")
        XCTAssertTrue(output.contains("[auth.json]"),
                      "Only the filename component of a tilde path should appear: got\n\(output)")
    }

    func testTableFormatterShortenAuthSourceNonPathPassesThrough() {
        let nonPath = "Browser Cookies (Chrome/Brave/Arc/Edge)"
        let accountDetails = DetailedUsage(authSource: nonPath)
        let dummyAccount = ProviderAccountResult(
            accountIndex: 1,
            accountId: "other",
            usage: .quotaBased(remaining: 50, entitlement: 200, overagePermitted: false),
            details: nil
        )
        let account = ProviderAccountResult(
            accountIndex: 0,
            accountId: "carol",
            usage: .quotaBased(remaining: 200, entitlement: 500, overagePermitted: false),
            details: accountDetails
        )
        let result = ProviderResult(
            usage: .quotaBased(remaining: 200, entitlement: 500, overagePermitted: false),
            details: nil,
            accounts: [account, dummyAccount]
        )
        let output = TableFormatter.format([.copilot: result])

        XCTAssertTrue(output.contains("[\(nonPath)]"),
                      "Non-path auth source should pass through unchanged: got\n\(output)")
    }

    // MARK: Multi-account code path coverage

    func testTableFormatterMultiAccountRowsAppear() {
        let account1 = ProviderAccountResult(
            accountIndex: 0,
            accountId: "alice",
            usage: .quotaBased(remaining: 500, entitlement: 1500, overagePermitted: true),
            details: DetailedUsage(authSource: "~/.config/auth.json")
        )
        let account2 = ProviderAccountResult(
            accountIndex: 1,
            accountId: "bob",
            usage: .quotaBased(remaining: 300, entitlement: 1500, overagePermitted: true),
            details: DetailedUsage(authSource: "/usr/local/copilot/creds.json")
        )
        let aggregate = ProviderUsage.quotaBased(remaining: 800, entitlement: 3000, overagePermitted: true)
        let result = ProviderResult(usage: aggregate, details: nil, accounts: [account1, account2])

        let output = TableFormatter.format([.copilot: result])

        XCTAssertTrue(output.contains("Copilot (alice)"),
                      "First account row should appear: got\n\(output)")
        XCTAssertTrue(output.contains("Copilot (bob)"),
                      "Second account row should appear: got\n\(output)")
        XCTAssertTrue(output.contains("[auth.json]"),
                      "Tilde-prefixed path should be shortened: got\n\(output)")
        XCTAssertTrue(output.contains("[creds.json]"),
                      "Absolute path should be shortened: got\n\(output)")
    }

    // MARK: Gemini multi-account separator width

    func testTableFormatterSeparatorWidthGeminiMultiAccount() {
        let accounts = [
            GeminiAccountQuota(accountIndex: 0, email: "user1@gmail.com", accountId: "sub-abc", remainingPercentage: 80, modelBreakdown: [:], authSource: "test", earliestReset: nil, modelResetTimes: [:]),
            GeminiAccountQuota(accountIndex: 1, email: "a-very-long-user@example.com", accountId: "sub-xyz", remainingPercentage: 60, modelBreakdown: [:], authSource: "test", earliestReset: nil, modelResetTimes: [:])
        ]
        let details = DetailedUsage(geminiAccounts: accounts)
        let usage = ProviderUsage.quotaBased(remaining: 60, entitlement: 100, overagePermitted: false)
        let result = ProviderResult(usage: usage, details: details)

        let output = TableFormatter.format([.geminiCLI: result])
        let lines = output.components(separatedBy: "\n")
        guard lines.count >= 2 else {
            XCTFail("Expected at least 2 lines in table output")
            return
        }

        let separator = lines[1]
        let dataRows = lines.dropFirst(2).filter { !$0.isEmpty }

        for row in dataRows {
            XCTAssertLessThanOrEqual(row.count, separator.count,
                                     "Separator must be at least as wide as every data row. Row: \(row)")
        }
    }
    // MARK: - Z.AI CREDIT_LIMIT (lite tier) formatter tests

    private func zaiCreditOnlyResult() -> ProviderResult {
        let details = DetailedUsage(
            tokenUsagePercent: 1,
            tokenUsageReset: Date(timeIntervalSince1970: 1786717056),
            tokenUsageUsed: 27,
            tokenUsageTotal: 2000,
            weeklyUsagePercent: 1,
            weeklyUsageReset: Date(timeIntervalSince1970: 1787301777),
            weeklyUsageUsed: 27,
            weeklyUsageTotal: 10000
        )
        let usage = ProviderUsage.quotaBased(remaining: 99, entitlement: 100, overagePermitted: false)
        return ProviderResult(usage: usage, details: details)
    }

    /// Table must surface both the 5-hour session window and the weekly window.
    func testZaiTableShowsBothCreditWindows() {
        let output = TableFormatter.format([.zaiCodingPlan: zaiCreditOnlyResult()])
        XCTAssertTrue(output.contains("1%,1%"), "Usage column should show both windows, got:\n\(output)")
        XCTAssertTrue(output.contains("99/100 remaining"), "Metrics should show overall remaining, got:\n\(output)")
    }

    /// JSON must include the weekly window fields alongside token/MCP.
    func testZaiJSONIncludesWeeklyWindow() throws {
        let json = try JSONFormatter.format([.zaiCodingPlan: zaiCreditOnlyResult()])
        XCTAssertTrue(json.contains("\"tokenUsagePercent\" : 1"), "Missing tokenUsagePercent in:\n\(json)")
        XCTAssertTrue(json.contains("\"weeklyUsagePercent\" : 1"), "Missing weeklyUsagePercent in:\n\(json)")
        XCTAssertTrue(json.contains("\"weeklyUsageUsed\" : 27"), "Missing weeklyUsageUsed in:\n\(json)")
        XCTAssertTrue(json.contains("\"weeklyUsageTotal\" : 10000"), "Missing weeklyUsageTotal in:\n\(json)")
        XCTAssertTrue(json.contains("\"weeklyResetsAt\""), "Missing weeklyResetsAt in:\n\(json)")
    }

    // MARK: - Claude window formatter tests

    private func claudeDetails(fiveHour: Double, sevenDay: Double) -> DetailedUsage {
        DetailedUsage(
            fiveHourUsage: fiveHour,
            fiveHourReset: Date(timeIntervalSince1970: 1798296000),
            sevenDayUsage: sevenDay,
            sevenDayReset: Date(timeIntervalSince1970: 1798531200)
        )
    }

    private func claudeJSON(_ result: ProviderResult) throws -> [String: Any] {
        let json = try JSONFormatter.format([.claude: result])
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]])
        return try XCTUnwrap(root["claude"])
    }

    /// JSON must include both Claude windows and keep the existing aggregate fields.
    func testClaudeJSONIncludesBothWindows() throws {
        let usage = ProviderUsage.quotaBased(remaining: 82, entitlement: 100, overagePermitted: false)
        let claude = try claudeJSON(ProviderResult(usage: usage, details: claudeDetails(fiveHour: 8, sevenDay: 18)))

        XCTAssertEqual(claude["fiveHourUsage"] as? Double, 8)
        XCTAssertEqual(claude["fiveHourResetsAt"] as? String, "2026-12-26T14:40:00Z")
        XCTAssertEqual(claude["sevenDayUsage"] as? Double, 18)
        XCTAssertEqual(claude["sevenDayResetsAt"] as? String, "2026-12-29T08:00:00Z")
        XCTAssertEqual(claude["usagePercentage"] as? Double, 18)
        XCTAssertEqual(claude["remaining"] as? Int, 82)
    }

    /// Windows missing from the API response must be omitted, not reported as 0.
    func testClaudeJSONOmitsMissingWindows() throws {
        let usage = ProviderUsage.quotaBased(remaining: 82, entitlement: 100, overagePermitted: false)
        let claude = try claudeJSON(ProviderResult(usage: usage, details: DetailedUsage(sevenDayUsage: 18)))

        XCTAssertEqual(claude["sevenDayUsage"] as? Double, 18)
        XCTAssertNil(claude["fiveHourUsage"])
        XCTAssertNil(claude["fiveHourResetsAt"])
        XCTAssertNil(claude["sevenDayResetsAt"])
    }

    /// With several accounts, each entry must carry its own windows. The top level must not,
    /// because its totals come from the most used account and its details from the first.
    func testClaudeJSONIncludesWindowsPerAccount() throws {
        let accounts = [(8.0, 18.0), (40.0, 60.0)].enumerated().map { index, windows in
            ProviderAccountResult(
                accountIndex: index,
                accountId: "account-\(index)",
                usage: .quotaBased(remaining: 100 - Int(windows.1), entitlement: 100, overagePermitted: false),
                details: claudeDetails(fiveHour: windows.0, sevenDay: windows.1)
            )
        }
        let usage = ProviderUsage.quotaBased(remaining: 40, entitlement: 100, overagePermitted: false)
        let claude = try claudeJSON(ProviderResult(usage: usage, details: accounts[0].details, accounts: accounts))

        let entries = try XCTUnwrap(claude["accounts"] as? [[String: Any]])
        XCTAssertEqual(entries.map { $0["fiveHourUsage"] as? Double }, [8, 40])
        XCTAssertEqual(entries.map { $0["sevenDayUsage"] as? Double }, [18, 60])
        XCTAssertEqual(claude["usagePercentage"] as? Double, 60)
        for field in ["fiveHourUsage", "fiveHourResetsAt", "sevenDayUsage", "sevenDayResetsAt"] {
            XCTAssertNil(claude[field], "\(field) must only appear per account")
        }
    }

    /// An account without usage data (e.g. an expired login) must not hide the working account's windows.
    func testClaudeJSONKeepsWindowsWithOneUsableAccount() throws {
        let usage = ProviderUsage.quotaBased(remaining: 82, entitlement: 100, overagePermitted: false)
        let details = claudeDetails(fiveHour: 8, sevenDay: 18)
        let accounts = [
            ProviderAccountResult(accountIndex: 0, accountId: "working", usage: usage, details: details),
            ProviderAccountResult(
                accountIndex: 1,
                accountId: "expired",
                usage: .quotaBased(remaining: 0, entitlement: 0, overagePermitted: false),
                details: DetailedUsage(authErrorMessage: "Token expired")
            )
        ]
        let claude = try claudeJSON(ProviderResult(usage: usage, details: details, accounts: accounts))

        XCTAssertEqual(claude["fiveHourUsage"] as? Double, 8)
        XCTAssertEqual(claude["sevenDayUsage"] as? Double, 18)
    }

    // MARK: - Balance-style pay-as-you-go formatter tests (DeepSeek)

    /// Table metrics must show the remaining balance (CNY) instead of
    /// "Cost unavailable" when cost is nil and the ledger is present.
    func testDeepSeekTableShowsRemainingBalance() {
        let balances = [
            ProviderBalanceInfo(currency: "CNY", totalBalance: 103.49, grantedBalance: 0.0, toppedUpBalance: 103.49)
        ]
        let details = DetailedUsage(
            creditsBalance: 103.49,
            balanceCurrency: "CNY",
            balanceGranted: 0.0,
            balanceToppedUp: 103.49
        )
        let usage = ProviderUsage.payAsYouGo(utilization: 0, cost: nil, resetsAt: nil)
        let result = ProviderResult(usage: usage, details: details, balanceInfos: balances)

        let output = TableFormatter.format([.deepSeek: result])
        XCTAssertTrue(output.contains("¥103.49 CNY remaining"), "Table should show CNY remaining balance, got:\n\(output)")
        XCTAssertFalse(output.contains("Cost unavailable"), "Balance must not be reported as unavailable:\n\(output)")
    }

    /// JSON must emit balance/currency/granted/topped-up for balance-style
    /// pay-as-you-go providers, omit "cost", and mirror the ledger in the
    /// balances array.
    func testDeepSeekJSONIncludesBalanceFields() throws {
        let balances = [
            ProviderBalanceInfo(currency: "CNY", totalBalance: 103.49, grantedBalance: 0.0, toppedUpBalance: 103.49)
        ]
        let details = DetailedUsage(
            creditsBalance: 103.49,
            balanceCurrency: "CNY",
            balanceGranted: 0.0,
            balanceToppedUp: 103.49
        )
        let usage = ProviderUsage.payAsYouGo(utilization: 0, cost: nil, resetsAt: nil)
        let result = ProviderResult(usage: usage, details: details, balanceInfos: balances)

        let json = try JSONFormatter.format([.deepSeek: result])
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]])
        let provider = try XCTUnwrap(payload["deepseek"])
        // Compare JSON numbers rather than their platform-dependent decimal spelling.
        XCTAssertEqual(try XCTUnwrap(provider["balance"] as? Double), 103.49, accuracy: 0.000_001)
        XCTAssertEqual(provider["currency"] as? String, "CNY")
        XCTAssertEqual(provider["grantedBalance"] as? Double, 0)
        XCTAssertEqual(try XCTUnwrap(provider["toppedUpBalance"] as? Double), 103.49, accuracy: 0.000_001)
        XCTAssertNil(provider["cost"])

        let formattedBalances = try XCTUnwrap(provider["balances"] as? [[String: Any]])
        XCTAssertEqual(formattedBalances.map { $0["currency"] as? String }, ["CNY"])
        XCTAssertEqual(try XCTUnwrap(formattedBalances[0]["balance"] as? Double), 103.49, accuracy: 0.000_001)
    }

    func testDeepSeekFormattersPreserveCNYAndUSDBalances() throws {
        let balances = [
            ProviderBalanceInfo(currency: "CNY", totalBalance: 0.0, grantedBalance: 0.0, toppedUpBalance: 0.0),
            ProviderBalanceInfo(currency: "USD", totalBalance: 26.0, grantedBalance: 0.0, toppedUpBalance: 26.0)
        ]
        let details = DetailedUsage(
            creditsBalance: 26.0,
            balanceCurrency: "USD",
            balanceGranted: 0.0,
            balanceToppedUp: 26.0
        )
        let result = ProviderResult(
            usage: .payAsYouGo(utilization: 0, cost: nil, resetsAt: nil),
            details: details,
            balanceInfos: balances
        )

        let table = TableFormatter.format([.deepSeek: result])
        XCTAssertTrue(table.contains("¥0.00 CNY remaining"), "Missing zero CNY balance:\n\(table)")
        XCTAssertTrue(table.contains("$26.00 USD remaining"), "Missing funded USD balance:\n\(table)")

        let json = try JSONFormatter.format([.deepSeek: result])
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]])
        let provider = try XCTUnwrap(payload["deepseek"])
        let formattedBalances = try XCTUnwrap(provider["balances"] as? [[String: Any]])
        XCTAssertEqual(formattedBalances.map { $0["currency"] as? String }, ["CNY", "USD"])
        XCTAssertEqual(formattedBalances.compactMap { $0["balance"] as? Double }, [0.0, 26.0])
        XCTAssertEqual(formattedBalances.compactMap { $0["toppedUpBalance"] as? Double }, [0.0, 26.0])
        XCTAssertEqual(provider["balance"] as? Double, 26.0)
        XCTAssertEqual(provider["currency"] as? String, "USD")
    }

    /// Providers with a real cost keep the existing "$x spent" rendering.
    func testPayAsYouGoWithCostKeepsSpentRendering() throws {
        let usage = ProviderUsage.payAsYouGo(utilization: 0, cost: 12.34, resetsAt: nil)
        let result = ProviderResult(usage: usage, details: nil)

        let table = TableFormatter.format([.openRouter: result])
        XCTAssertTrue(table.contains("$12.34 spent"), "Table should show spent cost, got:\n\(table)")

        let json = try JSONFormatter.format([.openRouter: result])
        XCTAssertTrue(json.contains("\"cost\" : 12.34"), "JSON should keep cost, got:\n\(json)")
    }
}
