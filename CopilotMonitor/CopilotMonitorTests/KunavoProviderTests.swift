import XCTest
import SQLite3
@testable import OpenCode_Bar

final class KunavoProviderTests: XCTestCase {
    private static let testKey = "sk-kn-" + String(repeating: "a", count: 40)

    // All requests are intercepted, including unexpected hosts and methods.
    private final class BalanceProtocol: URLProtocol {
        static var reply: ((URLRequest) -> (Int, String))?

        override static func canInit(with request: URLRequest) -> Bool { true }
        override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            guard let url = request.url, let reply = Self.reply else {
                XCTFail("Unexpected request")
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let (status, body) = reply(request)
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func tearDown() {
        BalanceProtocol.reply = nil
        super.tearDown()
    }

    private func fixturePaths() throws -> (home: URL, store: URL) {
        let temporary = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        let home = temporary.appendingPathComponent(UUID().uuidString)
        let store = home.appendingPathComponent(".local/share/opencode")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return (home, store)
    }

    private func makeProvider() throws -> KunavoProvider {
        let (home, store) = try fixturePaths()
        let value = #"{"kunavo":{"type":"api","key":"\#(Self.testKey)"}}"#
        try Data(value.utf8).write(to: store.appendingPathComponent("auth.json"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BalanceProtocol.self]
        return KunavoProvider(
            tokenManager: TokenManager(homeDirectory: home, environment: [:]),
            session: URLSession(configuration: configuration)
        )
    }

    private let wallet = """
    {
      "object":"balance", "balance_usd":5, "reserved_usd":3.52, "available_usd":1.48,
      "api_key":{"name":"not-for-output", "monthly_limit":null, "group_monthly_limit":null},
      "account":{"monthly_cap":null}
    }
    """

    private let budgets = """
    {
      "object":"balance", "balance_usd":8.50, "reserved_usd":1.25, "available_usd":7.25,
      "api_key":{
        "monthly_limit":{"limit_usd":5, "spent_usd":1, "remaining_usd":4, "resets_at":"2027-01-01T00:00:00.000Z"},
        "group_monthly_limit":{"limit_usd":2, "spent_usd":1.5, "remaining_usd":0.5, "resets_at":"2027-01-01T00:00:00Z"}
      },
      "account":{"monthly_cap":{"limit_usd":18, "spent_usd":19, "remaining_usd":0, "resets_at":"2027-01-01T00:00:00.000Z"}}
    }
    """

    private func output(_ result: ProviderResult) throws -> [String: Any] {
        let json = try JSONFormatter.format([.kunavo: result])
        XCTAssertFalse(json.contains("not-for-output"))
        XCTAssertFalse(json.contains(Self.testKey))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]])
        return try XCTUnwrap(object["kunavo"])
    }

    @MainActor
    func testAvailableWalletOnlyNoGenerationOrSpend() async throws {
        let provider = try makeProvider()
        let onlyRequest = expectation(description: "One balance request")
        onlyRequest.assertForOverFulfill = true
        BalanceProtocol.reply = { [wallet] request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.kunavo.com/v1/balance")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.httpBody)
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Kunavo-Setup"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(Self.testKey)")
            onlyRequest.fulfill()
            return (200, wallet)
        }
        let result = try await provider.fetch()
        await fulfillment(of: [onlyRequest], timeout: 1)
        XCTAssertEqual(provider.identifier, .kunavo)
        XCTAssertEqual(provider.type, .payAsYouGo)
        XCTAssertTrue(ProviderSubscriptionPresets.presets(for: .kunavo).isEmpty)
        XCTAssertNil(result.usage.cost)
        XCTAssertEqual(result.details?.creditsBalance, 1.48)
        XCTAssertEqual(StatusBarController.balanceStatusText(for: result), "$1.48 available")
        let balance = try XCTUnwrap(result.details?.kunavoBalance)
        XCTAssertEqual(StatusBarController.kunavoBalanceRowTexts(balance), ["Wallet available: $1.48", "Reserved: $3.52"])
        let cli = try output(result)
        XCTAssertEqual(cli["balance"] as? Double, 1.48)
        XCTAssertEqual(cli["availableUsd"] as? Double, 1.48)
        XCTAssertEqual(cli["reservedUsd"] as? Double, 3.52)
        XCTAssertEqual(cli["currency"] as? String, "USD")
        XCTAssertNil(cli["cost"])
        XCTAssertTrue(try XCTUnwrap(cli["monthlyLimits"] as? [String: Any]).isEmpty)
    }

    @MainActor
    func testIndependentKeyGroupAndAccountLimits() async throws {
        BalanceProtocol.reply = { [budgets] _ in (200, budgets) }
        let result = try await makeProvider().fetch()
        let details = try XCTUnwrap(result.details)
        let decoded = try JSONDecoder().decode(DetailedUsage.self, from: JSONEncoder().encode(details))
        let wallet = try XCTUnwrap(decoded.kunavoBalance)
        XCTAssertEqual(wallet.monthlyLimits.map { $0.limit.remainingUsd }, [4, 0.5, 0])
        let rows = StatusBarController.kunavoBalanceRowTexts(wallet)
        XCTAssertTrue(rows.contains("Key: $4.00 of $5.00 left this month"))
        XCTAssertTrue(rows.contains("Group: $0.50 of $2.00 left this month"))
        XCTAssertTrue(rows.contains("Account: $0.00 of $18.00 left this month"))
        XCTAssertEqual(rows.filter { $0.hasPrefix("Resets: ") }.count, 1)
        XCTAssertEqual(StatusBarController.balanceStatusText(for: result), "$7.25 available, limit reached")
        let cli = try output(result)
        let limits = try XCTUnwrap(cli["monthlyLimits"] as? [String: [String: Any]])
        XCTAssertEqual(limits["key"]?["remainingUsd"] as? Double, 4)
        XCTAssertEqual(limits["group"]?["remainingUsd"] as? Double, 0.5)
        XCTAssertEqual(limits["account"]?["remainingUsd"] as? Double, 0)
        XCTAssertEqual(limits["account"]?["spentUsd"] as? Double, 19)
        XCTAssertEqual(limits["key"]?["resetsAt"] as? String, "2027-01-01T00:00:00Z")
        let table = TableFormatter.format([.kunavo: result])
        XCTAssertTrue(table.contains("group $0.50 left this month"))
        XCTAssertFalse(table.contains("spent"))
        let manager = ProviderManager(providers: [])
        let total = await manager.calculateTotalOverageCost(from: [.kunavo: result])
        XCTAssertEqual(total, 0)
    }

    func testZeroBudgetDoesNotMeanUnlimitedOrEmptyWallet() async throws {
        let zeroLimit = wallet.replacingOccurrences(
            of: #""monthly_limit":null"#,
            with: #""monthly_limit":{"limit_usd":0,"spent_usd":0,"remaining_usd":0,"resets_at":"2027-01-01T00:00:00Z"}"#
        )
        BalanceProtocol.reply = { _ in (200, zeroLimit) }
        let result = try await makeProvider().fetch()
        let balance = try XCTUnwrap(result.details?.kunavoBalance)
        XCTAssertEqual(balance.availableUsd, 1.48)
        XCTAssertEqual(balance.monthlyLimits.map(\.scope), ["key"])
        XCTAssertTrue(balance.statusText.contains("limit reached"))
    }

    func testMicrodollarPrecisionIsNotRecomputed() async throws {
        let rounded = wallet.replacingOccurrences(of: "1.48", with: "0.000001")
            .replacingOccurrences(of: "3.52", with: "4.999998")
        BalanceProtocol.reply = { _ in (200, rounded) }
        let result = try await makeProvider().fetch()
        XCTAssertEqual(try output(result)["availableUsd"] as? Double, 0.000001)
        XCTAssertTrue(TableFormatter.format([.kunavo: result]).contains("<$0.01 available"))
    }

    func testErrorsDoNotExposeResponseBodiesOrReuseCachedBudgets() async throws {
        let provider = try makeProvider()
        let manager = ProviderManager(providers: [provider])
        BalanceProtocol.reply = { [budgets] _ in (200, budgets) }
        let initial = await manager.fetchAll()
        XCTAssertNotNil(initial.results[.kunavo])
        for status in [401, 403, 307, 429, 500] {
            BalanceProtocol.reply = { _ in (status, "private response") }
            let update = await manager.fetchAll()
            XCTAssertNil(update.results[.kunavo])
            let error = try XCTUnwrap(update.errors[.kunavo])
            XCTAssertTrue(error.contains(status == 401 || status == 403 ? "Authentication failed" : "HTTP \(status)"))
            XCTAssertFalse(error.contains("private response"))
        }
    }

    func testInvalidResponseDoesNotBecomeAZeroOrUnlimitedBalance() async throws {
        let provider = try makeProvider()
        let badResponses = [
            "{}", wallet.replacingOccurrences(of: "1.48", with: "-1"),
            wallet.replacingOccurrences(of: "available_usd", with: "total_usd"),
            wallet.replacingOccurrences(of: "monthly_limit", with: "other"),
            budgets.replacingOccurrences(of: "2027-01-01", with: "invalid"),
            budgets.replacingOccurrences(of: "0.5", with: "-1")
        ]
        for body in badResponses {
            BalanceProtocol.reply = { _ in (200, body) }
            do {
                _ = try await provider.fetch()
                XCTFail("Invalid response was accepted")
            } catch ProviderError.decodingError {
                // A malformed ceiling must not silently disappear.
            }
        }
    }

    func testOpenCodeV2AndWrongCredentialTypes() throws {
        let (home, store) = try fixturePaths()
        for entry in [
            #"{"type":"oauth","access":"\#(Self.testKey)"}"#,
            #"{"type":"api","key":"sk-kn-mgmt-example"}"#,
            #"{"type":"api","key":"other-provider"}"#,
            #"{"type":"api","key":"sk-kn-value\ninjected"}"#
        ] {
            try Data(#"{"kunavo":\#(entry)}"#.utf8).write(to: store.appendingPathComponent("auth.json"))
            XCTAssertNil(TokenManager(homeDirectory: home, environment: [:]).getKunavoAPIKey())
        }
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(store.appendingPathComponent("opencode.db").path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        let sql = """
        CREATE TABLE credential (integration_id TEXT, value TEXT, active INTEGER, time_updated INTEGER);
        INSERT INTO credential VALUES ('kunavo', '{"type":"key","key":"\(Self.testKey)"}', 1, 20);
        """
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
        let manager = TokenManager(homeDirectory: home, environment: [:])
        XCTAssertEqual(manager.getKunavoAPIKey(), Self.testKey)
        XCTAssertTrue(manager.openCodeAuthSourceLabel.hasSuffix("opencode.db"))
    }
}
