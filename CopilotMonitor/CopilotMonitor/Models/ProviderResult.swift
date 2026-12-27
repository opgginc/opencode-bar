import Foundation

enum UsagePercentDisplayFormatter {
    static func string(from percent: Double) -> String {
        let normalized = min(max(percent, 0.0), 999.0)
        if normalized > 0.0, normalized < 1.0 {
            return "1%"
        }
        return String(format: "%.0f%%", normalized)
    }

    static func wholePercent(from percent: Double) -> Int {
        let normalized = min(max(percent, 0.0), 100.0)
        if normalized > 0.0, normalized < 1.0 {
            return 1
        }
        return Int(normalized.rounded())
    }
}

enum StatusBarQuotaVisibilityPolicy {
    static let exhaustedUsageThreshold = 100.0

    static func visibleCandidates<Candidate>(
        from candidates: [Candidate],
        usedPercent: (Candidate) -> Double
    ) -> [Candidate] {
        let candidatesWithQuotaLeft = candidates.filter {
            usedPercent($0) < exhaustedUsageThreshold
        }

        return candidatesWithQuotaLeft.isEmpty ? candidates : candidatesWithQuotaLeft
    }
}

struct ProviderBalanceInfo: Equatable {
    let currency: String
    let totalBalance: Double
    let grantedBalance: Double?
    let toppedUpBalance: Double?

    var currencySymbol: String {
        DetailedUsage.balanceCurrencySymbol(for: currency)
    }

    /// The single definition of "funded" shared by the status-bar title,
    /// the main pay-as-you-go row and the provider's legacy primary-balance
    /// scalars, so those surfaces can never disagree.
    var isFunded: Bool { totalBalance > 0 }
}

struct ProviderResult {
    let usage: ProviderUsage
    let details: DetailedUsage?
    let accounts: [ProviderAccountResult]?
    let balanceInfos: [ProviderBalanceInfo]?

    init(
        usage: ProviderUsage,
        details: DetailedUsage?,
        accounts: [ProviderAccountResult]? = nil,
        balanceInfos: [ProviderBalanceInfo]? = nil
    ) {
        self.usage = usage
        self.details = details
        self.accounts = accounts
        self.balanceInfos = balanceInfos
    }

    var remainingBalanceInfos: [ProviderBalanceInfo]? {
        guard case .payAsYouGo(_, nil, _) = usage,
              let balanceInfos, !balanceInfos.isEmpty else {
            return nil
        }
        return balanceInfos
    }
}

/// Per-account usage for providers that support multiple accounts
struct ProviderAccountResult {
    let accountIndex: Int
    let accountId: String?
    let usage: ProviderUsage
    let details: DetailedUsage?

    /// Stable identifier for subscription key derivation.
    /// Prefers email over accountId because email is invariant across API
    /// success/failure, while accountId (e.g. UUID) may only resolve when
    /// the identity API responds successfully.
    var subscriptionId: String? {
        if let email = details?.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !email.isEmpty {
            return email
        }
        return accountId
    }
}

struct GeminiAccountQuota: Codable {
    let accountIndex: Int
    let email: String
    let accountId: String?
    let remainingPercentage: Double
    let modelBreakdown: [String: Double]
    let authSource: String
    let authUsageSummary: String?
    /// Earliest reset time among all model quotas for this account
    let earliestReset: Date?
    /// Reset time for each model (key: modelId, value: reset date)
    let modelResetTimes: [String: Date]

    init(
        accountIndex: Int,
        email: String,
        accountId: String? = nil,
        remainingPercentage: Double,
        modelBreakdown: [String: Double],
        authSource: String,
        authUsageSummary: String? = nil,
        earliestReset: Date?,
        modelResetTimes: [String: Date]
    ) {
        self.accountIndex = accountIndex
        self.email = email
        self.accountId = accountId
        self.remainingPercentage = remainingPercentage
        self.modelBreakdown = modelBreakdown
        self.authSource = authSource
        self.authUsageSummary = authUsageSummary
        self.earliestReset = earliestReset
        self.modelResetTimes = modelResetTimes
    }
}

struct DetailedUsage {
    // Original fields
    let dailyUsage: Double?
    let weeklyUsage: Double?
    let monthlyUsage: Double?
    let totalCredits: Double?
    let remainingCredits: Double?
    let limit: Double?
    let limitRemaining: Double?
    let resetPeriod: String?

    // Claude-specific fields (5h/7d windows)
    let fiveHourUsage: Double?
    let fiveHourReset: Date?
    let sevenDayUsage: Double?
    let sevenDayReset: Date?

    // Claude model breakdown
    let sonnetUsage: Double?
    let sonnetReset: Date?
    let opusUsage: Double?
    let opusReset: Date?
    let fableUsage: Double?
    let fableReset: Date?

    // Generic model breakdown (Gemini, Antigravity)
    let modelBreakdown: [String: Double]?
    /// Reset time for each model (key: model label/id, value: reset date)
    let modelResetTimes: [String: Date]?

    // Codex-specific fields (multiple windows)
    let secondaryUsage: Double?
    let secondaryReset: Date?
    let primaryReset: Date?
    let codexPrimaryWindowLabel: String?
    let codexPrimaryWindowHours: Int?
    let codexSecondaryWindowLabel: String?
    let codexSecondaryWindowHours: Int?
    let sparkUsage: Double?
    let sparkReset: Date?
    let sparkSecondaryUsage: Double?
    let sparkSecondaryReset: Date?
    let sparkWindowLabel: String?
    let sparkPrimaryWindowLabel: String?
    let sparkPrimaryWindowHours: Int?
    let sparkSecondaryWindowLabel: String?
    let sparkSecondaryWindowHours: Int?

    // Codex/Antigravity plan info
    let creditsBalance: Double?
    let planType: String?

    // Primary DeepSeek balance for legacy scalar formatters. The full
    // multi-currency response is retained on ProviderResult.balanceInfos.
    let balanceCurrency: String?
    let balanceGranted: Double?
    let balanceToppedUp: Double?
    let kunavoBalance: KunavoBalance?

    /// Currency symbol for `balanceCurrency` (e.g. "USD" -> "$", "CNY" -> "¥").
    /// Falls back to the raw code with a trailing space for unknown currencies.
    var balanceCurrencySymbol: String {
        Self.balanceCurrencySymbol(for: balanceCurrency)
    }

    static func balanceCurrencySymbol(for currency: String?) -> String {
        switch currency?.uppercased() {
        case "USD", "US": return "$"
        case "CNY", "RMB": return "¥"
        case let code? where !code.isEmpty: return code + " "
        default: return ""
        }
    }

    // Chutes-specific value cap tracking
    let chutesMonthlyValueCapUSD: Double?
    let chutesMonthlyValueUsedUSD: Double?
    let chutesMonthlyValueUsedPercent: Double?

    // OpenCode Go usage windows
    let openCodeGoMonthlyUsage: Double?
    let openCodeGoMonthlyReset: Date?
    let openCodeGoModelCount: Int?

    // Claude extra usage toggle
    let extraUsageEnabled: Bool?
    // Claude extra usage (monthly credits limit + usage)
    let extraUsageMonthlyLimitUSD: Double?
    let extraUsageUsedUSD: Double?
    let extraUsageUtilizationPercent: Double?

    // OpenCode Zen stats
    let sessions: Int?
    let messages: Int?
    let avgCostPerDay: Double?

    // var: mutated during candidate merging for email fallback
    var email: String?

    // History and cost tracking
    let dailyHistory: [DailyUsage]?
    let monthlyCost: Double?
    let creditsRemaining: Double?
    let creditsTotal: Double?

    // Authentication source info (displayed as "Token From:" or "Cookies From:")
    var authSource: String?
    // Human-friendly source labels (displayed as "Using in:")
    var authUsageSummary: String?
    // Authentication failure hint for account-level fallback rows.
    var authErrorMessage: String?

    // Multiple Gemini accounts support
    let geminiAccounts: [GeminiAccountQuota]?

    // Z.ai monitoring fields
    let tokenUsagePercent: Double?
    let tokenUsageReset: Date?
    let tokenUsageUsed: Int?
    let tokenUsageTotal: Int?
    let mcpUsagePercent: Double?
    let mcpUsageReset: Date?
    let mcpUsageUsed: Int?
    let mcpUsageTotal: Int?
    /// Second CREDIT_LIMIT window (lite tier): rolling 7-day weekly quota
    /// (unit=6). Populated when a plan only reports CREDIT_LIMIT items.
    let weeklyUsagePercent: Double?
    let weeklyUsageReset: Date?
    let weeklyUsageUsed: Int?
    let weeklyUsageTotal: Int?
    let modelUsageTokens: Int?
    let modelUsageCalls: Int?
    let toolNetworkSearchCount: Int?
    let toolWebReadCount: Int?
    let toolZreadCount: Int?

    // Cursor quota windows
    let cursorAutoUsage: Double?
    let cursorAutoReset: Date?
    let cursorApiUsage: Double?
    let cursorApiReset: Date?

    // Copilot-specific fields (overage tracking)
    let copilotOverageCost: Double?
    let copilotOverageRequests: Double?
    let copilotUsedRequests: Int?
    let copilotLimitRequests: Int?
    let copilotQuotaResetDateUTC: Date?

    init(
        dailyUsage: Double? = nil,
        weeklyUsage: Double? = nil,
        monthlyUsage: Double? = nil,
        totalCredits: Double? = nil,
        remainingCredits: Double? = nil,
        limit: Double? = nil,
        limitRemaining: Double? = nil,
        resetPeriod: String? = nil,
        fiveHourUsage: Double? = nil,
        fiveHourReset: Date? = nil,
        sevenDayUsage: Double? = nil,
        sevenDayReset: Date? = nil,
        sonnetUsage: Double? = nil,
        sonnetReset: Date? = nil,
        opusUsage: Double? = nil,
        opusReset: Date? = nil,
        fableUsage: Double? = nil,
        fableReset: Date? = nil,
        modelBreakdown: [String: Double]? = nil,
        modelResetTimes: [String: Date]? = nil,
        secondaryUsage: Double? = nil,
        secondaryReset: Date? = nil,
        primaryReset: Date? = nil,
        codexPrimaryWindowLabel: String? = nil,
        codexPrimaryWindowHours: Int? = nil,
        codexSecondaryWindowLabel: String? = nil,
        codexSecondaryWindowHours: Int? = nil,
        sparkUsage: Double? = nil,
        sparkReset: Date? = nil,
        sparkSecondaryUsage: Double? = nil,
        sparkSecondaryReset: Date? = nil,
        sparkWindowLabel: String? = nil,
        sparkPrimaryWindowLabel: String? = nil,
        sparkPrimaryWindowHours: Int? = nil,
        sparkSecondaryWindowLabel: String? = nil,
        sparkSecondaryWindowHours: Int? = nil,
        creditsBalance: Double? = nil,
        planType: String? = nil,
        balanceCurrency: String? = nil,
        balanceGranted: Double? = nil,
        balanceToppedUp: Double? = nil,
        kunavoBalance: KunavoBalance? = nil,
        chutesMonthlyValueCapUSD: Double? = nil,
        chutesMonthlyValueUsedUSD: Double? = nil,
        chutesMonthlyValueUsedPercent: Double? = nil,
        openCodeGoMonthlyUsage: Double? = nil,
        openCodeGoMonthlyReset: Date? = nil,
        openCodeGoModelCount: Int? = nil,
        extraUsageEnabled: Bool? = nil,
        extraUsageMonthlyLimitUSD: Double? = nil,
        extraUsageUsedUSD: Double? = nil,
        extraUsageUtilizationPercent: Double? = nil,
        sessions: Int? = nil,
        messages: Int? = nil,
        avgCostPerDay: Double? = nil,
        email: String? = nil,
        dailyHistory: [DailyUsage]? = nil,
        monthlyCost: Double? = nil,
        creditsRemaining: Double? = nil,
        creditsTotal: Double? = nil,
        authSource: String? = nil,
        authUsageSummary: String? = nil,
        authErrorMessage: String? = nil,
        geminiAccounts: [GeminiAccountQuota]? = nil,
        tokenUsagePercent: Double? = nil,
        tokenUsageReset: Date? = nil,
        tokenUsageUsed: Int? = nil,
        tokenUsageTotal: Int? = nil,
        mcpUsagePercent: Double? = nil,
        mcpUsageReset: Date? = nil,
        mcpUsageUsed: Int? = nil,
        mcpUsageTotal: Int? = nil,
        weeklyUsagePercent: Double? = nil,
        weeklyUsageReset: Date? = nil,
        weeklyUsageUsed: Int? = nil,
        weeklyUsageTotal: Int? = nil,
        modelUsageTokens: Int? = nil,
        modelUsageCalls: Int? = nil,
        toolNetworkSearchCount: Int? = nil,
        toolWebReadCount: Int? = nil,
        toolZreadCount: Int? = nil,
        cursorAutoUsage: Double? = nil,
        cursorAutoReset: Date? = nil,
        cursorApiUsage: Double? = nil,
        cursorApiReset: Date? = nil,
        copilotOverageCost: Double? = nil,
        copilotOverageRequests: Double? = nil,
        copilotUsedRequests: Int? = nil,
        copilotLimitRequests: Int? = nil,
        copilotQuotaResetDateUTC: Date? = nil
    ) {
        self.dailyUsage = dailyUsage
        self.weeklyUsage = weeklyUsage
        self.monthlyUsage = monthlyUsage
        self.totalCredits = totalCredits
        self.remainingCredits = remainingCredits
        self.limit = limit
        self.limitRemaining = limitRemaining
        self.resetPeriod = resetPeriod
        self.fiveHourUsage = fiveHourUsage
        self.fiveHourReset = fiveHourReset
        self.sevenDayUsage = sevenDayUsage
        self.sevenDayReset = sevenDayReset
        self.sonnetUsage = sonnetUsage
        self.sonnetReset = sonnetReset
        self.opusUsage = opusUsage
        self.opusReset = opusReset
        self.fableUsage = fableUsage
        self.fableReset = fableReset
        self.modelBreakdown = modelBreakdown
        self.modelResetTimes = modelResetTimes
        self.secondaryUsage = secondaryUsage
        self.secondaryReset = secondaryReset
        self.primaryReset = primaryReset
        self.codexPrimaryWindowLabel = codexPrimaryWindowLabel
        self.codexPrimaryWindowHours = codexPrimaryWindowHours
        self.codexSecondaryWindowLabel = codexSecondaryWindowLabel
        self.codexSecondaryWindowHours = codexSecondaryWindowHours
        self.sparkUsage = sparkUsage
        self.sparkReset = sparkReset
        self.sparkSecondaryUsage = sparkSecondaryUsage
        self.sparkSecondaryReset = sparkSecondaryReset
        self.sparkWindowLabel = sparkWindowLabel
        self.sparkPrimaryWindowLabel = sparkPrimaryWindowLabel
        self.sparkPrimaryWindowHours = sparkPrimaryWindowHours
        self.sparkSecondaryWindowLabel = sparkSecondaryWindowLabel
        self.sparkSecondaryWindowHours = sparkSecondaryWindowHours
        self.creditsBalance = creditsBalance
        self.planType = planType
        self.balanceCurrency = balanceCurrency
        self.balanceGranted = balanceGranted
        self.balanceToppedUp = balanceToppedUp
        self.kunavoBalance = kunavoBalance
        self.chutesMonthlyValueCapUSD = chutesMonthlyValueCapUSD
        self.chutesMonthlyValueUsedUSD = chutesMonthlyValueUsedUSD
        self.chutesMonthlyValueUsedPercent = chutesMonthlyValueUsedPercent
        self.openCodeGoMonthlyUsage = openCodeGoMonthlyUsage
        self.openCodeGoMonthlyReset = openCodeGoMonthlyReset
        self.openCodeGoModelCount = openCodeGoModelCount
        self.extraUsageEnabled = extraUsageEnabled
        self.extraUsageMonthlyLimitUSD = extraUsageMonthlyLimitUSD
        self.extraUsageUsedUSD = extraUsageUsedUSD
        self.extraUsageUtilizationPercent = extraUsageUtilizationPercent
        self.sessions = sessions
        self.messages = messages
        self.avgCostPerDay = avgCostPerDay
        self.email = email
        self.dailyHistory = dailyHistory
        self.monthlyCost = monthlyCost
        self.creditsRemaining = creditsRemaining
        self.creditsTotal = creditsTotal
        self.authSource = authSource
        self.authUsageSummary = authUsageSummary
        self.authErrorMessage = authErrorMessage
        self.geminiAccounts = geminiAccounts
        self.tokenUsagePercent = tokenUsagePercent
        self.tokenUsageReset = tokenUsageReset
        self.tokenUsageUsed = tokenUsageUsed
        self.tokenUsageTotal = tokenUsageTotal
        self.mcpUsagePercent = mcpUsagePercent
        self.mcpUsageReset = mcpUsageReset
        self.mcpUsageUsed = mcpUsageUsed
        self.mcpUsageTotal = mcpUsageTotal
        self.weeklyUsagePercent = weeklyUsagePercent
        self.weeklyUsageReset = weeklyUsageReset
        self.weeklyUsageUsed = weeklyUsageUsed
        self.weeklyUsageTotal = weeklyUsageTotal
        self.modelUsageTokens = modelUsageTokens
        self.modelUsageCalls = modelUsageCalls
        self.toolNetworkSearchCount = toolNetworkSearchCount
        self.toolWebReadCount = toolWebReadCount
        self.toolZreadCount = toolZreadCount
        self.cursorAutoUsage = cursorAutoUsage
        self.cursorAutoReset = cursorAutoReset
        self.cursorApiUsage = cursorApiUsage
        self.cursorApiReset = cursorApiReset
        self.copilotOverageCost = copilotOverageCost
        self.copilotOverageRequests = copilotOverageRequests
        self.copilotUsedRequests = copilotUsedRequests
        self.copilotLimitRequests = copilotLimitRequests
        self.copilotQuotaResetDateUTC = copilotQuotaResetDateUTC
    }
}

extension DetailedUsage: Codable {
    enum CodingKeys: String, CodingKey {
        case dailyUsage, weeklyUsage, monthlyUsage, totalCredits, remainingCredits
        case limit, limitRemaining, resetPeriod
        case fiveHourUsage, fiveHourReset, sevenDayUsage, sevenDayReset
        case sonnetUsage, sonnetReset, opusUsage, opusReset, fableUsage, fableReset, modelBreakdown, modelResetTimes
        case secondaryUsage, secondaryReset, primaryReset
        case codexPrimaryWindowLabel, codexPrimaryWindowHours, codexSecondaryWindowLabel, codexSecondaryWindowHours
        case sparkUsage, sparkReset, sparkSecondaryUsage, sparkSecondaryReset, sparkWindowLabel
        case sparkPrimaryWindowLabel, sparkPrimaryWindowHours, sparkSecondaryWindowLabel, sparkSecondaryWindowHours
        case creditsBalance, planType, balanceCurrency, balanceGranted, balanceToppedUp, kunavoBalance
        case chutesMonthlyValueCapUSD, chutesMonthlyValueUsedUSD, chutesMonthlyValueUsedPercent
        case openCodeGoMonthlyUsage, openCodeGoMonthlyReset, openCodeGoModelCount
        case extraUsageEnabled
        case extraUsageMonthlyLimitUSD, extraUsageUsedUSD, extraUsageUtilizationPercent
        case sessions, messages, avgCostPerDay, email
        case dailyHistory, monthlyCost, creditsRemaining, creditsTotal
        case authSource, authUsageSummary, authErrorMessage, geminiAccounts
        case tokenUsagePercent, tokenUsageReset, tokenUsageUsed, tokenUsageTotal
        case mcpUsagePercent, mcpUsageReset, mcpUsageUsed, mcpUsageTotal
        case weeklyUsagePercent, weeklyUsageReset, weeklyUsageUsed, weeklyUsageTotal
        case modelUsageTokens, modelUsageCalls
        case toolNetworkSearchCount, toolWebReadCount, toolZreadCount
        case cursorAutoUsage, cursorAutoReset, cursorApiUsage, cursorApiReset
        case copilotOverageCost, copilotOverageRequests, copilotUsedRequests, copilotLimitRequests, copilotQuotaResetDateUTC
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dailyUsage = try container.decodeIfPresent(Double.self, forKey: .dailyUsage)
        weeklyUsage = try container.decodeIfPresent(Double.self, forKey: .weeklyUsage)
        monthlyUsage = try container.decodeIfPresent(Double.self, forKey: .monthlyUsage)
        totalCredits = try container.decodeIfPresent(Double.self, forKey: .totalCredits)
        remainingCredits = try container.decodeIfPresent(Double.self, forKey: .remainingCredits)
        limit = try container.decodeIfPresent(Double.self, forKey: .limit)
        limitRemaining = try container.decodeIfPresent(Double.self, forKey: .limitRemaining)
        resetPeriod = try container.decodeIfPresent(String.self, forKey: .resetPeriod)
        fiveHourUsage = try container.decodeIfPresent(Double.self, forKey: .fiveHourUsage)
        fiveHourReset = try container.decodeIfPresent(Date.self, forKey: .fiveHourReset)
        sevenDayUsage = try container.decodeIfPresent(Double.self, forKey: .sevenDayUsage)
        sevenDayReset = try container.decodeIfPresent(Date.self, forKey: .sevenDayReset)
        sonnetUsage = try container.decodeIfPresent(Double.self, forKey: .sonnetUsage)
        sonnetReset = try container.decodeIfPresent(Date.self, forKey: .sonnetReset)
        opusUsage = try container.decodeIfPresent(Double.self, forKey: .opusUsage)
        opusReset = try container.decodeIfPresent(Date.self, forKey: .opusReset)
        fableUsage = try container.decodeIfPresent(Double.self, forKey: .fableUsage)
        fableReset = try container.decodeIfPresent(Date.self, forKey: .fableReset)
        modelBreakdown = try container.decodeIfPresent([String: Double].self, forKey: .modelBreakdown)
        modelResetTimes = try container.decodeIfPresent([String: Date].self, forKey: .modelResetTimes)
        secondaryUsage = try container.decodeIfPresent(Double.self, forKey: .secondaryUsage)
        secondaryReset = try container.decodeIfPresent(Date.self, forKey: .secondaryReset)
        primaryReset = try container.decodeIfPresent(Date.self, forKey: .primaryReset)
        codexPrimaryWindowLabel = try container.decodeIfPresent(String.self, forKey: .codexPrimaryWindowLabel)
        codexPrimaryWindowHours = try container.decodeIfPresent(Int.self, forKey: .codexPrimaryWindowHours)
        codexSecondaryWindowLabel = try container.decodeIfPresent(String.self, forKey: .codexSecondaryWindowLabel)
        codexSecondaryWindowHours = try container.decodeIfPresent(Int.self, forKey: .codexSecondaryWindowHours)
        sparkUsage = try container.decodeIfPresent(Double.self, forKey: .sparkUsage)
        sparkReset = try container.decodeIfPresent(Date.self, forKey: .sparkReset)
        sparkSecondaryUsage = try container.decodeIfPresent(Double.self, forKey: .sparkSecondaryUsage)
        sparkSecondaryReset = try container.decodeIfPresent(Date.self, forKey: .sparkSecondaryReset)
        sparkWindowLabel = try container.decodeIfPresent(String.self, forKey: .sparkWindowLabel)
        sparkPrimaryWindowLabel = try container.decodeIfPresent(String.self, forKey: .sparkPrimaryWindowLabel)
        sparkPrimaryWindowHours = try container.decodeIfPresent(Int.self, forKey: .sparkPrimaryWindowHours)
        sparkSecondaryWindowLabel = try container.decodeIfPresent(String.self, forKey: .sparkSecondaryWindowLabel)
        sparkSecondaryWindowHours = try container.decodeIfPresent(Int.self, forKey: .sparkSecondaryWindowHours)
        creditsBalance = try container.decodeIfPresent(Double.self, forKey: .creditsBalance)
        planType = try container.decodeIfPresent(String.self, forKey: .planType)
        balanceCurrency = try container.decodeIfPresent(String.self, forKey: .balanceCurrency)
        balanceGranted = try container.decodeIfPresent(Double.self, forKey: .balanceGranted)
        balanceToppedUp = try container.decodeIfPresent(Double.self, forKey: .balanceToppedUp)
        kunavoBalance = try container.decodeIfPresent(KunavoBalance.self, forKey: .kunavoBalance)
        chutesMonthlyValueCapUSD = try container.decodeIfPresent(Double.self, forKey: .chutesMonthlyValueCapUSD)
        chutesMonthlyValueUsedUSD = try container.decodeIfPresent(Double.self, forKey: .chutesMonthlyValueUsedUSD)
        chutesMonthlyValueUsedPercent = try container.decodeIfPresent(Double.self, forKey: .chutesMonthlyValueUsedPercent)
        openCodeGoMonthlyUsage = try container.decodeIfPresent(Double.self, forKey: .openCodeGoMonthlyUsage)
        openCodeGoMonthlyReset = try container.decodeIfPresent(Date.self, forKey: .openCodeGoMonthlyReset)
        openCodeGoModelCount = try container.decodeIfPresent(Int.self, forKey: .openCodeGoModelCount)
        extraUsageEnabled = try container.decodeIfPresent(Bool.self, forKey: .extraUsageEnabled)
        extraUsageMonthlyLimitUSD = try container.decodeIfPresent(Double.self, forKey: .extraUsageMonthlyLimitUSD)
        extraUsageUsedUSD = try container.decodeIfPresent(Double.self, forKey: .extraUsageUsedUSD)
        extraUsageUtilizationPercent = try container.decodeIfPresent(Double.self, forKey: .extraUsageUtilizationPercent)
        sessions = try container.decodeIfPresent(Int.self, forKey: .sessions)
        messages = try container.decodeIfPresent(Int.self, forKey: .messages)
        avgCostPerDay = try container.decodeIfPresent(Double.self, forKey: .avgCostPerDay)
        email = try container.decodeIfPresent(String.self, forKey: .email)
        dailyHistory = try container.decodeIfPresent([DailyUsage].self, forKey: .dailyHistory)
        monthlyCost = try container.decodeIfPresent(Double.self, forKey: .monthlyCost)
        creditsRemaining = try container.decodeIfPresent(Double.self, forKey: .creditsRemaining)
        creditsTotal = try container.decodeIfPresent(Double.self, forKey: .creditsTotal)
        authSource = try container.decodeIfPresent(String.self, forKey: .authSource)
        authUsageSummary = try container.decodeIfPresent(String.self, forKey: .authUsageSummary)
        authErrorMessage = try container.decodeIfPresent(String.self, forKey: .authErrorMessage)
        geminiAccounts = try container.decodeIfPresent([GeminiAccountQuota].self, forKey: .geminiAccounts)
        tokenUsagePercent = try container.decodeIfPresent(Double.self, forKey: .tokenUsagePercent)
        tokenUsageReset = try container.decodeIfPresent(Date.self, forKey: .tokenUsageReset)
        tokenUsageUsed = try container.decodeIfPresent(Int.self, forKey: .tokenUsageUsed)
        tokenUsageTotal = try container.decodeIfPresent(Int.self, forKey: .tokenUsageTotal)
        mcpUsagePercent = try container.decodeIfPresent(Double.self, forKey: .mcpUsagePercent)
        mcpUsageReset = try container.decodeIfPresent(Date.self, forKey: .mcpUsageReset)
        mcpUsageUsed = try container.decodeIfPresent(Int.self, forKey: .mcpUsageUsed)
        mcpUsageTotal = try container.decodeIfPresent(Int.self, forKey: .mcpUsageTotal)
        weeklyUsagePercent = try container.decodeIfPresent(Double.self, forKey: .weeklyUsagePercent)
        weeklyUsageReset = try container.decodeIfPresent(Date.self, forKey: .weeklyUsageReset)
        weeklyUsageUsed = try container.decodeIfPresent(Int.self, forKey: .weeklyUsageUsed)
        weeklyUsageTotal = try container.decodeIfPresent(Int.self, forKey: .weeklyUsageTotal)
        modelUsageTokens = try container.decodeIfPresent(Int.self, forKey: .modelUsageTokens)
        modelUsageCalls = try container.decodeIfPresent(Int.self, forKey: .modelUsageCalls)
        toolNetworkSearchCount = try container.decodeIfPresent(Int.self, forKey: .toolNetworkSearchCount)
        toolWebReadCount = try container.decodeIfPresent(Int.self, forKey: .toolWebReadCount)
        toolZreadCount = try container.decodeIfPresent(Int.self, forKey: .toolZreadCount)
        cursorAutoUsage = try container.decodeIfPresent(Double.self, forKey: .cursorAutoUsage)
        cursorAutoReset = try container.decodeIfPresent(Date.self, forKey: .cursorAutoReset)
        cursorApiUsage = try container.decodeIfPresent(Double.self, forKey: .cursorApiUsage)
        cursorApiReset = try container.decodeIfPresent(Date.self, forKey: .cursorApiReset)
        copilotOverageCost = try container.decodeIfPresent(Double.self, forKey: .copilotOverageCost)
        copilotOverageRequests = try container.decodeIfPresent(Double.self, forKey: .copilotOverageRequests)
        copilotUsedRequests = try container.decodeIfPresent(Int.self, forKey: .copilotUsedRequests)
        copilotLimitRequests = try container.decodeIfPresent(Int.self, forKey: .copilotLimitRequests)
        copilotQuotaResetDateUTC = try container.decodeIfPresent(Date.self, forKey: .copilotQuotaResetDateUTC)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(dailyUsage, forKey: .dailyUsage)
        try container.encodeIfPresent(weeklyUsage, forKey: .weeklyUsage)
        try container.encodeIfPresent(monthlyUsage, forKey: .monthlyUsage)
        try container.encodeIfPresent(totalCredits, forKey: .totalCredits)
        try container.encodeIfPresent(remainingCredits, forKey: .remainingCredits)
        try container.encodeIfPresent(limit, forKey: .limit)
        try container.encodeIfPresent(limitRemaining, forKey: .limitRemaining)
        try container.encodeIfPresent(resetPeriod, forKey: .resetPeriod)
        try container.encodeIfPresent(fiveHourUsage, forKey: .fiveHourUsage)
        try container.encodeIfPresent(fiveHourReset, forKey: .fiveHourReset)
        try container.encodeIfPresent(sevenDayUsage, forKey: .sevenDayUsage)
        try container.encodeIfPresent(sevenDayReset, forKey: .sevenDayReset)
        try container.encodeIfPresent(sonnetUsage, forKey: .sonnetUsage)
        try container.encodeIfPresent(sonnetReset, forKey: .sonnetReset)
        try container.encodeIfPresent(opusUsage, forKey: .opusUsage)
        try container.encodeIfPresent(opusReset, forKey: .opusReset)
        try container.encodeIfPresent(fableUsage, forKey: .fableUsage)
        try container.encodeIfPresent(fableReset, forKey: .fableReset)
        try container.encodeIfPresent(modelBreakdown, forKey: .modelBreakdown)
        try container.encodeIfPresent(modelResetTimes, forKey: .modelResetTimes)
        try container.encodeIfPresent(secondaryUsage, forKey: .secondaryUsage)
        try container.encodeIfPresent(secondaryReset, forKey: .secondaryReset)
        try container.encodeIfPresent(primaryReset, forKey: .primaryReset)
        try container.encodeIfPresent(codexPrimaryWindowLabel, forKey: .codexPrimaryWindowLabel)
        try container.encodeIfPresent(codexPrimaryWindowHours, forKey: .codexPrimaryWindowHours)
        try container.encodeIfPresent(codexSecondaryWindowLabel, forKey: .codexSecondaryWindowLabel)
        try container.encodeIfPresent(codexSecondaryWindowHours, forKey: .codexSecondaryWindowHours)
        try container.encodeIfPresent(sparkUsage, forKey: .sparkUsage)
        try container.encodeIfPresent(sparkReset, forKey: .sparkReset)
        try container.encodeIfPresent(sparkSecondaryUsage, forKey: .sparkSecondaryUsage)
        try container.encodeIfPresent(sparkSecondaryReset, forKey: .sparkSecondaryReset)
        try container.encodeIfPresent(sparkWindowLabel, forKey: .sparkWindowLabel)
        try container.encodeIfPresent(sparkPrimaryWindowLabel, forKey: .sparkPrimaryWindowLabel)
        try container.encodeIfPresent(sparkPrimaryWindowHours, forKey: .sparkPrimaryWindowHours)
        try container.encodeIfPresent(sparkSecondaryWindowLabel, forKey: .sparkSecondaryWindowLabel)
        try container.encodeIfPresent(sparkSecondaryWindowHours, forKey: .sparkSecondaryWindowHours)
        try container.encodeIfPresent(creditsBalance, forKey: .creditsBalance)
        try container.encodeIfPresent(planType, forKey: .planType)
        try container.encodeIfPresent(balanceCurrency, forKey: .balanceCurrency)
        try container.encodeIfPresent(balanceGranted, forKey: .balanceGranted)
        try container.encodeIfPresent(balanceToppedUp, forKey: .balanceToppedUp)
        try container.encodeIfPresent(kunavoBalance, forKey: .kunavoBalance)
        try container.encodeIfPresent(chutesMonthlyValueCapUSD, forKey: .chutesMonthlyValueCapUSD)
        try container.encodeIfPresent(chutesMonthlyValueUsedUSD, forKey: .chutesMonthlyValueUsedUSD)
        try container.encodeIfPresent(chutesMonthlyValueUsedPercent, forKey: .chutesMonthlyValueUsedPercent)
        try container.encodeIfPresent(openCodeGoMonthlyUsage, forKey: .openCodeGoMonthlyUsage)
        try container.encodeIfPresent(openCodeGoMonthlyReset, forKey: .openCodeGoMonthlyReset)
        try container.encodeIfPresent(openCodeGoModelCount, forKey: .openCodeGoModelCount)
        try container.encodeIfPresent(extraUsageEnabled, forKey: .extraUsageEnabled)
        try container.encodeIfPresent(extraUsageMonthlyLimitUSD, forKey: .extraUsageMonthlyLimitUSD)
        try container.encodeIfPresent(extraUsageUsedUSD, forKey: .extraUsageUsedUSD)
        try container.encodeIfPresent(extraUsageUtilizationPercent, forKey: .extraUsageUtilizationPercent)
        try container.encodeIfPresent(sessions, forKey: .sessions)
        try container.encodeIfPresent(messages, forKey: .messages)
        try container.encodeIfPresent(avgCostPerDay, forKey: .avgCostPerDay)
        try container.encodeIfPresent(email, forKey: .email)
        try container.encodeIfPresent(dailyHistory, forKey: .dailyHistory)
        try container.encodeIfPresent(monthlyCost, forKey: .monthlyCost)
        try container.encodeIfPresent(creditsRemaining, forKey: .creditsRemaining)
        try container.encodeIfPresent(creditsTotal, forKey: .creditsTotal)
        try container.encodeIfPresent(authSource, forKey: .authSource)
        try container.encodeIfPresent(authUsageSummary, forKey: .authUsageSummary)
        try container.encodeIfPresent(authErrorMessage, forKey: .authErrorMessage)
        try container.encodeIfPresent(geminiAccounts, forKey: .geminiAccounts)
        try container.encodeIfPresent(tokenUsagePercent, forKey: .tokenUsagePercent)
        try container.encodeIfPresent(tokenUsageReset, forKey: .tokenUsageReset)
        try container.encodeIfPresent(tokenUsageUsed, forKey: .tokenUsageUsed)
        try container.encodeIfPresent(tokenUsageTotal, forKey: .tokenUsageTotal)
        try container.encodeIfPresent(mcpUsagePercent, forKey: .mcpUsagePercent)
        try container.encodeIfPresent(mcpUsageReset, forKey: .mcpUsageReset)
        try container.encodeIfPresent(mcpUsageUsed, forKey: .mcpUsageUsed)
        try container.encodeIfPresent(mcpUsageTotal, forKey: .mcpUsageTotal)
        try container.encodeIfPresent(weeklyUsagePercent, forKey: .weeklyUsagePercent)
        try container.encodeIfPresent(weeklyUsageReset, forKey: .weeklyUsageReset)
        try container.encodeIfPresent(weeklyUsageUsed, forKey: .weeklyUsageUsed)
        try container.encodeIfPresent(weeklyUsageTotal, forKey: .weeklyUsageTotal)
        try container.encodeIfPresent(modelUsageTokens, forKey: .modelUsageTokens)
        try container.encodeIfPresent(modelUsageCalls, forKey: .modelUsageCalls)
        try container.encodeIfPresent(toolNetworkSearchCount, forKey: .toolNetworkSearchCount)
        try container.encodeIfPresent(toolWebReadCount, forKey: .toolWebReadCount)
        try container.encodeIfPresent(toolZreadCount, forKey: .toolZreadCount)
        try container.encodeIfPresent(cursorAutoUsage, forKey: .cursorAutoUsage)
        try container.encodeIfPresent(cursorAutoReset, forKey: .cursorAutoReset)
        try container.encodeIfPresent(cursorApiUsage, forKey: .cursorApiUsage)
        try container.encodeIfPresent(cursorApiReset, forKey: .cursorApiReset)
        try container.encodeIfPresent(copilotOverageCost, forKey: .copilotOverageCost)
        try container.encodeIfPresent(copilotOverageRequests, forKey: .copilotOverageRequests)
        try container.encodeIfPresent(copilotUsedRequests, forKey: .copilotUsedRequests)
        try container.encodeIfPresent(copilotLimitRequests, forKey: .copilotLimitRequests)
        try container.encodeIfPresent(copilotQuotaResetDateUTC, forKey: .copilotQuotaResetDateUTC)
    }
}

enum FormatterError: LocalizedError {
    case encodingFailed
    case invalidData

    var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "Failed to encode data to JSON"
        case .invalidData:
            return "Invalid data format"
        }
    }
}

struct JSONFormatter {
    static func format(_ results: [ProviderIdentifier: ProviderResult]) throws -> String {
        var jsonDict: [String: [String: Any]] = [:]

        for (identifier, result) in results {
            var providerDict: [String: Any] = [:]

            switch result.usage {
            case .payAsYouGo(_, let cost, let resetsAt):
                providerDict["type"] = "pay-as-you-go"
                if let cost = cost {
                    providerDict["cost"] = cost
                }
                if let resetsAt = resetsAt {
                    let formatter = ISO8601DateFormatter()
                    providerDict["resetsAt"] = formatter.string(from: resetsAt)
                }
                // Balance-style providers (cost nil) expose the remaining
                // balance from details instead.
                if cost == nil, let details = result.details {
                    if let balance = details.creditsBalance {
                        providerDict["balance"] = balance
                    }
                    if let currency = details.balanceCurrency {
                        providerDict["currency"] = currency
                    }
                    if let granted = details.balanceGranted {
                        providerDict["grantedBalance"] = granted
                    }
                    if let toppedUp = details.balanceToppedUp {
                        providerDict["toppedUpBalance"] = toppedUp
                    }
                    if let wallet = details.kunavoBalance {
                        providerDict["availableUsd"] = wallet.availableUsd
                        providerDict["reservedUsd"] = wallet.reservedUsd
                        let formatter = ISO8601DateFormatter()
                        var limits: [String: [String: Any]] = [:]
                        for (scope, limit) in wallet.monthlyLimits {
                            limits[scope] = [
                                "limitUsd": limit.limitUsd, "spentUsd": limit.spentUsd,
                                "remainingUsd": limit.remainingUsd,
                                "resetsAt": formatter.string(from: limit.resetsAt)
                            ]
                        }
                        providerDict["monthlyLimits"] = limits
                    }
                }
                if let balanceInfos = result.remainingBalanceInfos {
                    providerDict["balances"] = balanceInfos.map { balance in
                        var ledger: [String: Any] = [
                            "currency": balance.currency,
                            "balance": balance.totalBalance
                        ]
                        ledger["grantedBalance"] = balance.grantedBalance
                        ledger["toppedUpBalance"] = balance.toppedUpBalance
                        return ledger
                    }
                }

            case .quotaBased(let remaining, let entitlement, let overagePermitted):
                providerDict["type"] = "quota-based"
                if entitlement == Int.max {
                    providerDict["remaining"] = "unlimited"
                    providerDict["entitlement"] = "unlimited"
                } else {
                    providerDict["remaining"] = remaining
                    providerDict["entitlement"] = entitlement
                }
                providerDict["overagePermitted"] = overagePermitted
                providerDict["usagePercentage"] = entitlement == Int.max ? 0.0 : result.usage.usagePercentage
            }

            if identifier == .minimaxCodingPlan {
                if let fiveHourUsage = result.details?.fiveHourUsage {
                    providerDict["fiveHourUsage"] = fiveHourUsage
                }
                if let sevenDayUsage = result.details?.sevenDayUsage {
                    providerDict["sevenDayUsage"] = sevenDayUsage
                }
            }

            // With several usable accounts, usagePercentage comes from the most used one but
            // details from the first, so the windows are only reported per account.
            let accountsWithUsage = result.accounts?.filter { ($0.usage.totalEntitlement ?? 0) > 0 }.count ?? 0
            if identifier == .claude, accountsWithUsage <= 1, let details = result.details {
                providerDict.merge(claudeWindowFields(details)) { _, new in new }
            }

            if identifier == .openCodeGo {
                if let fiveHourUsage = result.details?.fiveHourUsage {
                    providerDict["fiveHourUsage"] = fiveHourUsage
                }
                if let sevenDayUsage = result.details?.sevenDayUsage {
                    providerDict["sevenDayUsage"] = sevenDayUsage
                }
                if let monthlyUsage = result.details?.openCodeGoMonthlyUsage {
                    providerDict["monthlyUsagePercent"] = monthlyUsage
                }
                if let modelCount = result.details?.openCodeGoModelCount {
                    providerDict["modelCount"] = modelCount
                }
            }

            if identifier == .grok {
                if let monthlyUsage = result.details?.monthlyUsage {
                    providerDict["monthlyUsagePercent"] = monthlyUsage
                }
                if let resetDate = result.details?.primaryReset {
                    let formatter = ISO8601DateFormatter()
                    providerDict["monthlyResetsAt"] = formatter.string(from: resetDate)
                }
                if let email = result.details?.email {
                    providerDict["email"] = email
                }
                if let sessions = result.details?.sessions {
                    providerDict["localSessions"] = sessions
                }
                if let tokens = result.details?.messages {
                    providerDict["localTokens"] = tokens
                }
                if let modelBreakdown = result.details?.modelBreakdown {
                    providerDict["localModelCounts"] = modelBreakdown
                }
                if let accounts = result.accounts, !accounts.isEmpty {
                    var accountsArray: [[String: Any]] = []
                    for account in accounts {
                        var accountDict: [String: Any] = [:]
                        accountDict["index"] = account.accountIndex
                        if let accountId = account.accountId {
                            accountDict["accountId"] = accountId
                        }
                        if let email = account.details?.email {
                            accountDict["email"] = email
                        }
                        if let subscriptionId = account.subscriptionId {
                            accountDict["subscriptionId"] = subscriptionId
                        }
                        accountDict["usagePercentage"] = account.usage.usagePercentage
                        accountsArray.append(accountDict)
                    }
                    providerDict["accounts"] = accountsArray
                }
            }

            // Z.AI: include token, MCP and (lite tier) weekly usage windows
            if identifier == .zaiCodingPlan {
                if let tokenPercent = result.details?.tokenUsagePercent {
                    providerDict["tokenUsagePercent"] = tokenPercent
                }
                if let mcpPercent = result.details?.mcpUsagePercent {
                    providerDict["mcpUsagePercent"] = mcpPercent
                }
                if let weeklyPercent = result.details?.weeklyUsagePercent {
                    providerDict["weeklyUsagePercent"] = weeklyPercent
                }
                if let weeklyUsed = result.details?.weeklyUsageUsed {
                    providerDict["weeklyUsageUsed"] = weeklyUsed
                }
                if let weeklyTotal = result.details?.weeklyUsageTotal {
                    providerDict["weeklyUsageTotal"] = weeklyTotal
                }
                if let weeklyReset = result.details?.weeklyUsageReset {
                    let formatter = ISO8601DateFormatter()
                    providerDict["weeklyResetsAt"] = formatter.string(from: weeklyReset)
                }
            }

            if identifier == .geminiCLI, let accounts = result.details?.geminiAccounts, !accounts.isEmpty {
                var accountsArray: [[String: Any]] = []
                for account in accounts {
                    var accountDict: [String: Any] = [:]
                    accountDict["index"] = account.accountIndex
                    accountDict["email"] = account.email
                    if let accountId = account.accountId, !accountId.isEmpty {
                        accountDict["accountId"] = accountId
                    }
                    accountDict["remainingPercentage"] = account.remainingPercentage
                    accountDict["modelBreakdown"] = account.modelBreakdown
                    accountDict["authSource"] = account.authSource
                    accountsArray.append(accountDict)
                }
                providerDict["accounts"] = accountsArray
            }

            if let accounts = result.accounts, accounts.count > 1 {
                var accountsArray: [[String: Any]] = []
                for account in accounts {
                    var accountDict: [String: Any] = [:]
                    accountDict["index"] = account.accountIndex
                    if let accountId = account.accountId {
                        accountDict["accountId"] = accountId
                    }
                    if let authSource = account.details?.authSource {
                        accountDict["authSource"] = authSource
                    }
                    if identifier == .claude, let details = account.details {
                        accountDict.merge(claudeWindowFields(details)) { _, new in new }
                    }
                    accountDict["usagePercentage"] = account.usage.usagePercentage

                    switch account.usage {
                    case .quotaBased(let remaining, let entitlement, let overagePermitted):
                        if entitlement == Int.max {
                            accountDict["remaining"] = "unlimited"
                            accountDict["entitlement"] = "unlimited"
                        } else {
                            accountDict["remaining"] = remaining
                            accountDict["entitlement"] = entitlement
                        }
                        accountDict["overagePermitted"] = overagePermitted
                    case .payAsYouGo(_, let cost, _):
                        if let cost = cost {
                            accountDict["cost"] = cost
                        }
                    }

                    accountsArray.append(accountDict)
                }
                providerDict["accounts"] = accountsArray
            }

            jsonDict[identifier.rawValue] = providerDict
        }

        let jsonData = try JSONSerialization.data(withJSONObject: jsonDict, options: [.prettyPrinted, .sortedKeys])
        guard let jsonString = String(data: jsonData, encoding: .utf8) else {
            throw FormatterError.encodingFailed
        }

        return jsonString
    }

    /// Used percent and reset time of Claude's 5-hour and 7-day windows.
    private static func claudeWindowFields(_ details: DetailedUsage) -> [String: Any] {
        let formatter = ISO8601DateFormatter()
        var fields: [String: Any] = [:]
        if let fiveHourUsage = details.fiveHourUsage {
            fields["fiveHourUsage"] = fiveHourUsage
        }
        if let fiveHourReset = details.fiveHourReset {
            fields["fiveHourResetsAt"] = formatter.string(from: fiveHourReset)
        }
        if let sevenDayUsage = details.sevenDayUsage {
            fields["sevenDayUsage"] = sevenDayUsage
        }
        if let sevenDayReset = details.sevenDayReset {
            fields["sevenDayResetsAt"] = formatter.string(from: sevenDayReset)
        }
        return fields
    }
}

struct TableFormatter {
    private static let minProviderWidth = 20
    private static let typeWidth = 15
    private static let usageWidth = 10

    private static func isUnlimitedEntitlement(_ entitlement: Int) -> Bool {
        entitlement == Int.max
    }

    private static func formatQuotaUsagePercentage(remaining: Int, entitlement: Int) -> String {
        if isUnlimitedEntitlement(entitlement) {
            return "0%"
        }

        guard entitlement > 0 else { return "0%" }
        let used = entitlement - remaining
        let percentage = (Double(used) / Double(entitlement)) * 100
        return UsagePercentDisplayFormatter.string(from: percentage)
    }

    private static func formatQuotaMetrics(remaining: Int, entitlement: Int, overagePermitted: Bool) -> String {
        if isUnlimitedEntitlement(entitlement) {
            let remainingLabel = (remaining == Int.max) ? "∞" : "\(remaining)"
            return "\(remainingLabel)/Unlimited remaining"
        }

        if remaining >= 0 {
            return "\(remaining)/\(entitlement) remaining"
        }

        let overage = abs(remaining)
        return overagePermitted ? "\(overage) overage (allowed)" : "\(overage) overage (not allowed)"
    }

    private static func accountLabel(identifier: ProviderIdentifier, account: ProviderAccountResult) -> String {
        if let accountId = account.accountId, !accountId.isEmpty {
            return "\(identifier.displayName) (\(accountId))"
        } else {
            return "\(identifier.displayName) (#\(account.accountIndex + 1))"
        }
    }

    private static func geminiLabel(account: GeminiAccountQuota) -> String {
        return "Gemini (#\(account.accountIndex + 1))"
    }

    private static func shortenAuthSource(_ source: String) -> String {
        if source.hasPrefix("/") || source.hasPrefix("~") {
            return (source as NSString).lastPathComponent
        }
        return source
    }

    private static func computeMetricsWidth(
        _ sortedResults: [(key: ProviderIdentifier, value: ProviderResult)]
    ) -> Int {
        let minMetricsWidth = 30
        var maxWidth = minMetricsWidth
        for (identifier, result) in sortedResults {
            if identifier == .geminiCLI,
               let accounts = result.details?.geminiAccounts,
               accounts.count > 1 {
                for account in accounts {
                    let metricsStr: String
                    if let accountId = account.accountId, !accountId.isEmpty {
                        metricsStr = "\(String(format: "%.0f", account.remainingPercentage))% remaining (\(account.email), id: \(accountId))"
                    } else {
                        metricsStr = "\(String(format: "%.0f", account.remainingPercentage))% remaining (\(account.email))"
                    }
                    maxWidth = max(maxWidth, metricsStr.count)
                }
            } else if let accounts = result.accounts, accounts.count > 1 {
                for account in accounts {
                    let metricsStr: String
                    switch account.usage {
                    case .payAsYouGo(_, let cost, _):
                        if let cost = cost {
                            metricsStr = String(format: "$%.2f spent", cost)
                        } else {
                            metricsStr = "Cost unavailable"
                        }
                    case .quotaBased(let remaining, let entitlement, let overagePermitted):
                        metricsStr = formatQuotaMetrics(
                            remaining: remaining,
                            entitlement: entitlement,
                            overagePermitted: overagePermitted
                        )
                    }
                    let source = account.details?.authSource ?? ""
                    let sourceLabel = source.isEmpty ? "" : " [\(shortenAuthSource(source))]"
                    maxWidth = max(maxWidth, metricsStr.count + sourceLabel.count)
                }
            } else {
                maxWidth = max(maxWidth, formatMetrics(result).count)
            }
        }
        return maxWidth
    }

    private static func computeProviderWidth(
        _ sortedResults: [(key: ProviderIdentifier, value: ProviderResult)]
    ) -> Int {
        var maxWidth = minProviderWidth
        for (identifier, result) in sortedResults {
            if identifier == .geminiCLI,
               let accounts = result.details?.geminiAccounts,
               accounts.count > 1 {
                for account in accounts {
                    maxWidth = max(maxWidth, geminiLabel(account: account).count)
                }
            } else if let accounts = result.accounts, accounts.count > 1 {
                for account in accounts {
                    maxWidth = max(maxWidth, accountLabel(identifier: identifier, account: account).count)
                }
            } else {
                maxWidth = max(maxWidth, identifier.displayName.count)
            }
        }
        return maxWidth
    }

    static func format(_ results: [ProviderIdentifier: ProviderResult]) -> String {
        guard !results.isEmpty else {
            return "No provider data available"
        }

        let sortedResults = results.sorted { $0.key.displayName < $1.key.displayName }
        let providerWidth = computeProviderWidth(sortedResults)
        let metricsWidth = computeMetricsWidth(sortedResults)

        var output = ""

        output += formatHeader(providerWidth: providerWidth)
        output += "\n"
        output += formatSeparator(providerWidth: providerWidth, metricsWidth: metricsWidth)
        output += "\n"

        for (identifier, result) in sortedResults {
            if identifier == .geminiCLI,
               let accounts = result.details?.geminiAccounts,
               accounts.count > 1 {
                for account in accounts {
                    output += formatGeminiAccountRow(account: account, providerWidth: providerWidth)
                    output += "\n"
                }
            } else if let accounts = result.accounts, accounts.count > 1 {
                for account in accounts {
                    output += formatAccountRow(identifier: identifier, account: account, providerWidth: providerWidth)
                    output += "\n"
                }
            } else {
                output += formatRow(identifier: identifier, result: result, providerWidth: providerWidth)
                output += "\n"
            }
        }

        return output
    }

    private static func formatHeader(providerWidth: Int) -> String {
        let provider = "Provider".padding(toLength: providerWidth, withPad: " ", startingAt: 0)
        let type = "Type".padding(toLength: typeWidth, withPad: " ", startingAt: 0)
        let usage = "Usage".padding(toLength: usageWidth, withPad: " ", startingAt: 0)
        let metrics = "Key Metrics"

        return "\(provider)  \(type)  \(usage)  \(metrics)"
    }

    private static func formatSeparator(providerWidth: Int, metricsWidth: Int) -> String {
        let totalWidth = providerWidth + typeWidth + usageWidth + metricsWidth + 6
        return String(repeating: "─", count: totalWidth)
    }

    private static func formatRow(identifier: ProviderIdentifier, result: ProviderResult, providerWidth: Int) -> String {
        let providerName = identifier.displayName
        let providerPadded = providerName.padding(toLength: providerWidth, withPad: " ", startingAt: 0)

        let typeStr = getProviderType(result)
        let typePadded = typeStr.padding(toLength: typeWidth, withPad: " ", startingAt: 0)

        let usageStr = formatUsagePercentage(identifier: identifier, result: result)
        let usagePadded = usageStr.padding(toLength: usageWidth, withPad: " ", startingAt: 0)

        let metricsStr = formatMetrics(result)

        return "\(providerPadded)  \(typePadded)  \(usagePadded)  \(metricsStr)"
    }

    private static func getProviderType(_ result: ProviderResult) -> String {
        switch result.usage {
        case .payAsYouGo:
            return "Pay-as-you-go"
        case .quotaBased:
            return "Quota-based"
        }
    }

    private static func formatUsagePercentage(identifier: ProviderIdentifier, result: ProviderResult) -> String {
        switch result.usage {
        case .payAsYouGo:
            // Pay-as-you-go doesn't have meaningful usage percentage - show dash
            return "-"
        case .quotaBased:
            if identifier == .minimaxCodingPlan {
                let percents = [result.details?.fiveHourUsage, result.details?.sevenDayUsage].compactMap { $0 }
                if percents.count == 2 {
                    return percents.map { UsagePercentDisplayFormatter.string(from: $0) }.joined(separator: ",")
                }
            }
            if identifier == .openCodeGo {
                let percents = [
                    result.details?.fiveHourUsage,
                    result.details?.sevenDayUsage,
                    result.details?.openCodeGoMonthlyUsage
                ].compactMap { $0 }
                if percents.count >= 2 {
                    return percents.map { UsagePercentDisplayFormatter.string(from: $0) }.joined(separator: ",")
                }
            }
            if identifier == .grok, let monthlyUsage = result.details?.monthlyUsage {
                return UsagePercentDisplayFormatter.string(from: monthlyUsage)
            }
            // Z.AI: show token/MCP/weekly window percentages when available
            if identifier == .zaiCodingPlan {
                let percents = [
                    result.details?.tokenUsagePercent,
                    result.details?.mcpUsagePercent,
                    result.details?.weeklyUsagePercent
                ].compactMap { $0 }
                if percents.count >= 2 {
                    return percents.map { UsagePercentDisplayFormatter.string(from: $0) }.joined(separator: ",")
                }
            }
            switch result.usage {
            case .quotaBased(let remaining, let entitlement, _):
                return formatQuotaUsagePercentage(remaining: remaining, entitlement: entitlement)
            case .payAsYouGo:
                return "-"
            }
        }
    }

    private static func formatGeminiAccountRow(account: GeminiAccountQuota, providerWidth: Int) -> String {
        let label = geminiLabel(account: account)
        let providerPadded = label.padding(toLength: providerWidth, withPad: " ", startingAt: 0)
        let typePadded = "Quota-based".padding(toLength: typeWidth, withPad: " ", startingAt: 0)
        let usageStr = UsagePercentDisplayFormatter.string(from: 100 - account.remainingPercentage)
        let usagePadded = usageStr.padding(toLength: usageWidth, withPad: " ", startingAt: 0)

        let metricsStr: String
        if let accountId = account.accountId, !accountId.isEmpty {
            metricsStr = "\(String(format: "%.0f", account.remainingPercentage))% remaining (\(account.email), id: \(accountId))"
        } else {
            metricsStr = "\(String(format: "%.0f", account.remainingPercentage))% remaining (\(account.email))"
        }

        return "\(providerPadded)  \(typePadded)  \(usagePadded)  \(metricsStr)"
    }

    private static func formatAccountRow(identifier: ProviderIdentifier, account: ProviderAccountResult, providerWidth: Int) -> String {
        let label = accountLabel(identifier: identifier, account: account)
        let providerPadded = label.padding(toLength: providerWidth, withPad: " ", startingAt: 0)

        let typeStr: String
        let usageStr: String
        let metricsStr: String

        switch account.usage {
        case .payAsYouGo(_, let cost, _):
            typeStr = "Pay-as-you-go"
            usageStr = "-"
            if let cost = cost {
                metricsStr = String(format: "$%.2f spent", cost)
            } else {
                metricsStr = "Cost unavailable"
            }
        case .quotaBased(let remaining, let entitlement, let overagePermitted):
            typeStr = "Quota-based"
            usageStr = formatQuotaUsagePercentage(remaining: remaining, entitlement: entitlement)
            metricsStr = formatQuotaMetrics(
                remaining: remaining,
                entitlement: entitlement,
                overagePermitted: overagePermitted
            )
        }

        let source = account.details?.authSource ?? ""
        let sourceLabel = source.isEmpty ? "" : " [\(shortenAuthSource(source))]"

        let typePadded = typeStr.padding(toLength: typeWidth, withPad: " ", startingAt: 0)
        let usagePadded = usageStr.padding(toLength: usageWidth, withPad: " ", startingAt: 0)

        return "\(providerPadded)  \(typePadded)  \(usagePadded)  \(metricsStr)\(sourceLabel)"
    }

    private static func formatMetrics(_ result: ProviderResult) -> String {
        switch result.usage {
        case .payAsYouGo(_, let cost, let resetsAt):
            var metrics = ""

            if let cost = cost {
                metrics += String(format: "$%.2f spent", cost)
            } else if let wallet = result.details?.kunavoBalance {
                metrics = "\(wallet.statusText), \(KunavoBalance.dollars(wallet.reservedUsd)) reserved"
                for (scope, limit) in wallet.monthlyLimits {
                    metrics += ", \(scope) \(KunavoBalance.dollars(limit.remainingUsd)) left this month"
                }
            } else if let balanceInfos = result.remainingBalanceInfos {
                metrics = balanceInfos.map { balance in
                    String(format: "%@%.2f %@ remaining", balance.currencySymbol, balance.totalBalance, balance.currency)
                }.joined(separator: ", ")
            } else if let balance = result.details?.creditsBalance {
                // Balance-style providers (cost nil): show remaining balance.
                metrics += String(format: "%@%.2f remaining", result.details?.balanceCurrencySymbol ?? "", balance)
            } else {
                metrics += "Cost unavailable"
            }

            if let resetsAt = resetsAt {
                let formatter = DateFormatter()
                formatter.dateFormat = "MMM d"
                let resetDate = formatter.string(from: resetsAt)
                metrics += " (resets \(resetDate))"
            }

            return metrics

        case .quotaBased(let remaining, let entitlement, let overagePermitted):
            return formatQuotaMetrics(
                remaining: remaining,
                entitlement: entitlement,
                overagePermitted: overagePermitted
            )
        }
    }
}

/// Shared helper for deduplicating multi-account provider candidates.
struct CandidateDedupe {
    static func merge<T>(
        _ candidates: [T],
        accountId: (T) -> String?,
        isSameUsage: (T, T) -> Bool,
        priority: (T) -> Int,
        mergeCandidates: ((T, T) -> T)? = nil
    ) -> [T] {
        var results: [T] = []

        for candidate in candidates {
            if let candidateId = accountId(candidate),
               let index = results.firstIndex(where: { accountId($0) == candidateId }) {
                let existing = results[index]
                results[index] = preferredCandidate(
                    incoming: candidate,
                    existing: existing,
                    priority: priority,
                    mergeCandidates: mergeCandidates
                )
                continue
            }

            if let index = results.firstIndex(where: { isSameUsage($0, candidate) }) {
                let existing = results[index]
                results[index] = preferredCandidate(
                    incoming: candidate,
                    existing: existing,
                    priority: priority,
                    mergeCandidates: mergeCandidates
                )
                continue
            }

            results.append(candidate)
        }

        return results
    }

    private static func preferredCandidate<T>(
        incoming: T,
        existing: T,
        priority: (T) -> Int,
        mergeCandidates: ((T, T) -> T)?
    ) -> T {
        let incomingPriority = priority(incoming)
        let existingPriority = priority(existing)

        let preferred: T
        let secondary: T
        if incomingPriority > existingPriority {
            preferred = incoming
            secondary = existing
        } else {
            preferred = existing
            secondary = incoming
        }

        guard let mergeCandidates else {
            return preferred
        }
        return mergeCandidates(preferred, secondary)
    }
}

struct CopilotCandidateDedupeInput {
    let accountId: String?
    let email: String?
    let planType: String?
    let totalEntitlement: Int?
    let remainingQuota: Int?
    let usedRequests: Int?
    let limitRequests: Int?
    let isPlaceholder: Bool
}

struct CopilotCandidateDedupeSelectors<C> {
    let accountId: (C) -> String?
    let input: (C) -> CopilotCandidateDedupeInput
    let usage: (C) -> ProviderUsage
    let details: (C) -> DetailedUsage
    let priority: (C) -> Int
    let isPlaceholder: (C) -> Bool
}

enum CopilotCandidateDedupe {
    static func normalizedIdentity(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return normalized.isEmpty ? nil : normalized
    }

    static func shouldDropPlaceholder(_ candidate: CopilotCandidateDedupeInput) -> Bool {
        candidate.isPlaceholder && (candidate.totalEntitlement ?? 0) == 0
    }

    static func filterRemovingPlaceholders<C>(
        _ candidates: [C],
        input: (C) -> CopilotCandidateDedupeInput
    ) -> [C] {
        let hasRealUsage = candidates.contains { (input($0).totalEntitlement ?? 0) > 0 }
        guard hasRealUsage else { return candidates }
        return candidates.filter { !shouldDropPlaceholder(input($0)) }
    }

    static func mergeAccountCandidates<C>(
        _ candidates: [C],
        accountId: (C) -> String?,
        input: (C) -> CopilotCandidateDedupeInput,
        priority: (C) -> Int
    ) -> [C] {
        let filtered = filterRemovingPlaceholders(candidates, input: input)
        return CandidateDedupe.merge(
            filtered,
            accountId: { normalizedIdentity(accountId($0)) },
            isSameUsage: { isSameAccountUsage(input($0), input($1)) },
            priority: priority
        )
    }

    static func finalizeProviderResult<C>(
        candidates: [C],
        cookieCandidate: C?,
        selectors: CopilotCandidateDedupeSelectors<C>
    ) -> (result: ProviderResult, accountCount: Int) {
        let sorted = mergeAccountCandidates(
            candidates,
            accountId: selectors.accountId,
            input: selectors.input,
            priority: selectors.priority
        ).sorted { selectors.priority($0) > selectors.priority($1) }

        let accountResults: [ProviderAccountResult] = sorted.enumerated().map { index, candidate in
            ProviderAccountResult(
                accountIndex: index,
                accountId: selectors.accountId(candidate),
                usage: selectors.usage(candidate),
                details: selectors.details(candidate)
            )
        }

        let usageCandidates = accountResults.compactMap { result -> (remaining: Int, entitlement: Int)? in
            guard let remaining = result.usage.remainingQuota,
                  let entitlement = result.usage.totalEntitlement,
                  entitlement > 0 else {
                return nil
            }
            return (remaining: remaining, entitlement: entitlement)
        }

        let aggregateUsage: ProviderUsage
        if let minCandidate = usageCandidates.min(by: { $0.remaining < $1.remaining }) {
            aggregateUsage = ProviderUsage.quotaBased(
                remaining: max(0, minCandidate.remaining),
                entitlement: max(0, minCandidate.entitlement),
                overagePermitted: true
            )
        } else {
            aggregateUsage = ProviderUsage.quotaBased(
                remaining: 0,
                entitlement: 0,
                overagePermitted: true
            )
        }

        let primaryDetails = primaryDetails(
            accountResults: accountResults,
            cookieCandidate: cookieCandidate,
            details: selectors.details,
            isPlaceholder: selectors.isPlaceholder
        )

        return (
            ProviderResult(
                usage: aggregateUsage,
                details: primaryDetails,
                accounts: accountResults
            ),
            accountResults.count
        )
    }

    static func isSameAccountUsage(
        _ lhs: CopilotCandidateDedupeInput,
        _ rhs: CopilotCandidateDedupeInput
    ) -> Bool {
        guard lhs.totalEntitlement == rhs.totalEntitlement,
              lhs.remainingQuota == rhs.remainingQuota,
              (lhs.totalEntitlement ?? 0) > 0 else {
            return false
        }

        // Missing request counts are compatible so partial auth sources can still dedupe by identity.
        if let lhsUsed = lhs.usedRequests,
           let rhsUsed = rhs.usedRequests,
           lhsUsed != rhsUsed {
            return false
        }

        if let lhsLimit = lhs.limitRequests,
           let rhsLimit = rhs.limitRequests,
           lhsLimit != rhsLimit {
            return false
        }

        let lhsPlan = normalizedIdentity(lhs.planType)
        let rhsPlan = normalizedIdentity(rhs.planType)
        if let lhsPlan, let rhsPlan, lhsPlan != rhsPlan {
            return false
        }

        let lhsIdentity = identityCandidates(lhs)
        let rhsIdentity = identityCandidates(rhs)
        guard !lhsIdentity.isEmpty, !rhsIdentity.isEmpty else {
            return false
        }

        return !lhsIdentity.isDisjoint(with: rhsIdentity)
    }

    private static func primaryDetails<C>(
        accountResults: [ProviderAccountResult],
        cookieCandidate: C?,
        details: (C) -> DetailedUsage,
        isPlaceholder: (C) -> Bool
    ) -> DetailedUsage? {
        if let cookieCandidate,
           !isPlaceholder(cookieCandidate) {
            let cookieDetails = details(cookieCandidate)
            if cookieDetails.copilotOverageCost != nil || cookieDetails.copilotOverageRequests != nil {
                return cookieDetails
            }
        }

        return accountResults.first?.details ?? cookieCandidate.map(details)
    }

    private static func identityCandidates(_ candidate: CopilotCandidateDedupeInput) -> Set<String> {
        var identities = Set<String>()
        if let accountId = normalizedIdentity(candidate.accountId) {
            identities.insert(accountId)
        }
        if let email = normalizedIdentity(candidate.email) {
            identities.insert(email)
        }
        return identities
    }
}

/// Shared numeric parser for API response dictionaries.
/// APIs may return Double, Int, NSNumber, or String for numeric fields.
enum APIValueParser {
    /// Optional single-value coercion (Double/Int/NSNumber/numeric String).
    /// Nil when the value is missing or not numeric.
    static func parseDouble(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }

    static func parseDouble(from dict: [String: Any], keys: [String]) -> Double {
        for key in keys {
            if let value = dict[key] as? Double { return value }
            if let value = dict[key] as? Int { return Double(value) }
            if let value = dict[key] as? NSNumber { return value.doubleValue }
            if let str = dict[key] as? String, let parsed = Double(str) { return parsed }
        }
        return 0.0
    }

    static func parseInt(from dict: [String: Any], keys: [String]) -> Int {
        for key in keys {
            if let value = dict[key] as? Int { return value }
            if let value = dict[key] as? Double { return Int(value) }
            if let value = dict[key] as? NSNumber { return value.intValue }
            if let str = dict[key] as? String, let parsed = Int(str) { return parsed }
        }
        return 0
    }

    static func parseDate(from rawValue: String?) -> Date? {
        guard let rawValue = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines), !rawValue.isEmpty else {
            return nil
        }

        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractionalFormatter.date(from: rawValue) { return date }

        let plainFormatter = ISO8601DateFormatter()
        plainFormatter.formatOptions = [.withInternetDateTime]
        if let date = plainFormatter.date(from: rawValue) { return date }

        let dateOnlyFormatter = DateFormatter()
        dateOnlyFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateOnlyFormatter.dateFormat = "yyyy-MM-dd"
        if let utc = TimeZone(identifier: "UTC") {
            dateOnlyFormatter.timeZone = utc
        }
        return dateOnlyFormatter.date(from: rawValue)
    }

    static func formatResetDate(_ date: Date?) -> String? {
        guard let date = date else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, yyyy"
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}

enum ProviderDisplayPolicy {
    static func shouldShowRateLimitedErrorRow(
        identifier: ProviderIdentifier,
        errorMessage: String,
        result: ProviderResult?
    ) -> Bool {
        guard isRateLimitError(errorMessage) else { return false }
        return !hasDisplayableAccountRows(identifier: identifier, result: result)
    }

    static func hasDisplayableAccountRows(
        identifier: ProviderIdentifier,
        result: ProviderResult?
    ) -> Bool {
        guard let result else { return false }

        switch identifier {
        case .claude, .codex, .copilot, .grok:
            guard let accounts = result.accounts else { return false }
            return !accounts.isEmpty
        case .geminiCLI:
            guard let accounts = result.details?.geminiAccounts else { return false }
            return !accounts.isEmpty
        default:
            return false
        }
    }

    private static func isRateLimitError(_ errorMessage: String) -> Bool {
        let lowercased = errorMessage.lowercased()
        return lowercased.contains("rate limited")
            || lowercased.contains("rate_limit_error")
            || lowercased.contains("http 429")
            || lowercased.contains("too many requests")
    }
}

extension DetailedUsage {
    var hasAnyValue: Bool {
        return dailyUsage != nil || weeklyUsage != nil || monthlyUsage != nil
            || totalCredits != nil || remainingCredits != nil
            || limit != nil || limitRemaining != nil || resetPeriod != nil
            || fiveHourUsage != nil || fiveHourReset != nil
            || sevenDayUsage != nil || sevenDayReset != nil
            || sonnetUsage != nil || sonnetReset != nil
            || opusUsage != nil || opusReset != nil
            || fableUsage != nil || fableReset != nil
            || modelBreakdown != nil || modelResetTimes != nil
            || secondaryUsage != nil || secondaryReset != nil || primaryReset != nil
            || sparkUsage != nil || sparkReset != nil || sparkSecondaryUsage != nil || sparkSecondaryReset != nil || sparkWindowLabel != nil
            || creditsBalance != nil || planType != nil
            || weeklyUsagePercent != nil || weeklyUsageReset != nil || weeklyUsageUsed != nil || weeklyUsageTotal != nil
            || chutesMonthlyValueCapUSD != nil || chutesMonthlyValueUsedUSD != nil || chutesMonthlyValueUsedPercent != nil
            || openCodeGoMonthlyUsage != nil || openCodeGoMonthlyReset != nil || openCodeGoModelCount != nil
            || extraUsageEnabled != nil
            || extraUsageMonthlyLimitUSD != nil || extraUsageUsedUSD != nil || extraUsageUtilizationPercent != nil
            || sessions != nil || messages != nil || avgCostPerDay != nil
            || email != nil
            || dailyHistory != nil || monthlyCost != nil
            || creditsRemaining != nil || creditsTotal != nil
            || authSource != nil || authUsageSummary != nil || authErrorMessage != nil || geminiAccounts != nil
            || tokenUsagePercent != nil || tokenUsageReset != nil
            || tokenUsageUsed != nil || tokenUsageTotal != nil
            || mcpUsagePercent != nil || mcpUsageReset != nil
            || mcpUsageUsed != nil || mcpUsageTotal != nil
            || modelUsageTokens != nil || modelUsageCalls != nil
            || toolNetworkSearchCount != nil || toolWebReadCount != nil || toolZreadCount != nil
            || cursorAutoUsage != nil || cursorAutoReset != nil
            || cursorApiUsage != nil || cursorApiReset != nil
            || copilotOverageCost != nil || copilotOverageRequests != nil
            || copilotUsedRequests != nil || copilotLimitRequests != nil
            || copilotQuotaResetDateUTC != nil
    }
}
