import Foundation
import os.log

private let logger = Logger(subsystem: "com.opencodeproviders", category: "KunavoProvider")

/// Wallet funds and monthly budgets are separate constraints. One request
/// can count against all three budgets, so none of these figures is a cost
/// to add to the pay-as-you-go header.
struct KunavoBalance: Codable {
    struct Limit: Codable {
        let limitUsd: Double
        let spentUsd: Double
        let remainingUsd: Double
        let resetsAt: Date
    }

    let availableUsd: Double
    let reservedUsd: Double
    let key: Limit?
    let group: Limit?
    let account: Limit?

    var monthlyLimits: [(scope: String, limit: Limit)] {
        [("key", key), ("group", group), ("account", account)].compactMap { scope, limit in
            limit.map { (scope, $0) }
        }
    }

    static func dollars(_ amount: Double) -> String {
        if amount > 0 && amount < 0.01 { return "<$0.01" }
        return String(format: "$%.2f", amount)
    }

    var statusText: String {
        let suffix = monthlyLimits.contains { $0.limit.remainingUsd == 0 } ? ", limit reached" : ""
        return "\(Self.dollars(availableUsd)) available\(suffix)"
    }
}

/// Reads only the existing OpenCode "kunavo" entry. No generation request,
/// model probe, setup signal, or credential refresh is needed.
final class KunavoProvider: ProviderProtocol {
    let identifier: ProviderIdentifier = .kunavo
    let type: ProviderType = .payAsYouGo

    private let tokenManager: TokenManager
    private let session: URLSession

    init(tokenManager: TokenManager = .shared, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.tokenManager = tokenManager
        self.session = session
    }

    // The OpenCode key is a regular inference key. Never follow redirects
    // with it, even when the destination is on the same host.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    func fetch() async throws -> ProviderResult {
        guard let key = tokenManager.getKunavoAPIKey() else {
            throw ProviderError.authenticationFailed("Kunavo API key not available")
        }
        guard let url = URL(string: "https://api.kunavo.com/v1/balance") else {
            throw ProviderError.networkError("Invalid Kunavo balance URL")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: fetchTimeout)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request, delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.networkError("Invalid Kunavo response")
        }
        switch http.statusCode {
        case 200: break
        case 401, 403:
            throw ProviderError.authenticationFailed("Kunavo rejected the API key")
        default:
            throw ProviderError.networkError("Kunavo HTTP \(http.statusCode)")
        }

        let balance: KunavoBalance
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            decoder.dateDecodingStrategy = .custom { decoder in
                let stamp = try decoder.singleValueContainer().decode(String.self)
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions.insert(.withFractionalSeconds)
                guard let date = formatter.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp) else {
                    throw ProviderError.decodingError("Invalid monthly reset")
                }
                return date
            }
            balance = try decoder.decode(Response.self, from: data).balance
        } catch {
            // Do not log the response, which can include a key prefix and name.
            throw ProviderError.decodingError("Invalid Kunavo balance response")
        }

        logger.debug("Fetched Kunavo balance with \(balance.monthlyLimits.count) monthly limits")
        return ProviderResult(
            usage: .payAsYouGo(utilization: 0, cost: nil, resetsAt: nil),
            details: DetailedUsage(
                creditsBalance: balance.availableUsd,
                balanceCurrency: "USD",
                kunavoBalance: balance,
                authSource: tokenManager.openCodeAuthSourceLabel
            )
        )
    }

    private struct Response: Decodable {
        let balance: KunavoBalance

        enum Field: CodingKey {
            case object, availableUsd, reservedUsd, apiKey, account, monthlyLimit, groupMonthlyLimit, monthlyCap
        }

        init(from decoder: Decoder) throws {
            let root = try decoder.container(keyedBy: Field.self)
            let apiKey = try root.nestedContainer(keyedBy: Field.self, forKey: .apiKey)
            let account = try root.nestedContainer(keyedBy: Field.self, forKey: .account)
            // Require each field but allow null for an unset budget. The API
            // rounds available and remaining funds down to the microdollar;
            // subtracting separately rounded values can overstate them.
            balance = try KunavoBalance(
                availableUsd: root.decode(Double.self, forKey: .availableUsd),
                reservedUsd: root.decode(Double.self, forKey: .reservedUsd),
                key: apiKey.decode(KunavoBalance.Limit?.self, forKey: .monthlyLimit),
                group: apiKey.decode(KunavoBalance.Limit?.self, forKey: .groupMonthlyLimit),
                account: account.decode(KunavoBalance.Limit?.self, forKey: .monthlyCap)
            )
            guard try root.decode(String.self, forKey: .object) == "balance",
                  balance.availableUsd >= 0, balance.reservedUsd >= 0,
                  balance.monthlyLimits.allSatisfy({ item in
                      let limit = item.limit
                      return limit.spentUsd >= 0 && limit.remainingUsd >= 0 && limit.remainingUsd <= limit.limitUsd
                  }) else {
                throw ProviderError.decodingError("Invalid Kunavo amounts")
            }
        }
    }
}
