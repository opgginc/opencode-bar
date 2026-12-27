import Foundation
import Security
import SQLite3
import CommonCrypto
import os.log

private let logger = Logger(subsystem: "com.opencodeproviders", category: "TokenManager")

// MARK: - Data Structures for JSON Parsing

/// Provider credentials decoded from OpenCode's database or legacy auth.json.
struct OpenCodeAuth: Codable {
    struct OAuth: Codable {
        let type: String
        let access: String
        let refresh: String
        let expires: Int64
        let accountId: String?
        let idToken: String?
        let accountIdOverride: String?
        let organizationIdOverride: String?
        let accountIdSource: String?
        let accountLabel: String?
        let multiAccount: Bool?

        enum CodingKeys: String, CodingKey {
            case type, access, refresh, expires
            case accountId = "accountId"
            case idToken
            case accountIdOverride
            case organizationIdOverride
            case accountIdSource
            case accountLabel
            case multiAccount
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)

            type = (try? container.decode(String.self, forKey: .type)) ?? "oauth"

            let rawAccess = try container.decode(String.self, forKey: .access)
            let trimmedAccess = rawAccess.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedAccess.isEmpty {
                throw DecodingError.dataCorruptedError(
                    forKey: .access,
                    in: container,
                    debugDescription: "OAuth access token is empty"
                )
            }
            access = trimmedAccess

            refresh = (try? container.decode(String.self, forKey: .refresh))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                ?? ""

            expires = Self.decodeFlexibleInt64(from: container, forKey: .expires) ?? 0
            accountId = Self.decodeFlexibleString(from: container, forKey: .accountId)
            idToken = Self.decodeFlexibleString(from: container, forKey: .idToken)
            accountIdOverride = Self.decodeFlexibleString(from: container, forKey: .accountIdOverride)
            organizationIdOverride = Self.decodeFlexibleString(from: container, forKey: .organizationIdOverride)
            accountIdSource = Self.decodeFlexibleString(from: container, forKey: .accountIdSource)
            accountLabel = Self.decodeFlexibleString(from: container, forKey: .accountLabel)
            multiAccount = Self.decodeFlexibleBool(from: container, forKey: .multiAccount)
        }

        private static func decodeFlexibleInt64(
            from container: KeyedDecodingContainer<CodingKeys>,
            forKey key: CodingKeys
        ) -> Int64? {
            if let value = decodeLossyIfPresent(Int64.self, from: container, forKey: key) {
                return value
            }
            if let value = decodeLossyIfPresent(Int.self, from: container, forKey: key) {
                return Int64(value)
            }
            if let value = decodeLossyIfPresent(Double.self, from: container, forKey: key) {
                return Int64(value)
            }
            if let value = decodeLossyIfPresent(String.self, from: container, forKey: key) {
                return Int64(value.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return nil
        }

        private static func decodeFlexibleString(
            from container: KeyedDecodingContainer<CodingKeys>,
            forKey key: CodingKeys
        ) -> String? {
            if let value = decodeLossyIfPresent(String.self, from: container, forKey: key) {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            if let value = decodeLossyIfPresent(Int.self, from: container, forKey: key) {
                return String(value)
            }
            if let value = decodeLossyIfPresent(Int64.self, from: container, forKey: key) {
                return String(value)
            }
            if let value = decodeLossyIfPresent(Double.self, from: container, forKey: key) {
                let asInt = Int64(value)
                return String(asInt)
            }
            return nil
        }

        private static func decodeFlexibleBool(
            from container: KeyedDecodingContainer<CodingKeys>,
            forKey key: CodingKeys
        ) -> Bool? {
            if let value = decodeLossyIfPresent(Bool.self, from: container, forKey: key) {
                return value
            }
            if let value = decodeLossyIfPresent(Int.self, from: container, forKey: key) {
                return value != 0
            }
            if let value = decodeLossyIfPresent(String.self, from: container, forKey: key) {
                switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "true", "yes", "1":
                    return true
                case "false", "no", "0":
                    return false
                default:
                    return nil
                }
            }
            return nil
        }

        private static func decodeLossyIfPresent<T: Decodable>(
            _ type: T.Type,
            from container: KeyedDecodingContainer<CodingKeys>,
            forKey key: CodingKeys
        ) -> T? {
            do {
                return try container.decodeIfPresent(T.self, forKey: key)
            } catch {
                return nil
            }
        }
    }

    struct APIKey: Codable {
        let type: String
        let key: String

        enum CodingKeys: String, CodingKey {
            case type
            case key
            case access
            case token
            case apiKey
            case value
        }

        init(from decoder: Decoder) throws {
            if let singleValue = try? decoder.singleValueContainer(),
               let rawKey = try? singleValue.decode(String.self) {
                let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    throw DecodingError.dataCorruptedError(
                        in: singleValue,
                        debugDescription: "API key value is empty"
                    )
                }
                type = "apiKey"
                key = trimmed
                return
            }

            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = (try? container.decode(String.self, forKey: .type)) ?? "apiKey"

            let candidateKeys: [CodingKeys] = [.key, .access, .token, .apiKey, .value]
            var resolvedKey: String?
            for candidate in candidateKeys {
                let value: String?
                do {
                    value = try container.decodeIfPresent(String.self, forKey: candidate)
                } catch {
                    value = nil
                }
                if let value {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        resolvedKey = trimmed
                        break
                    }
                }
            }

            guard let resolvedKey else {
                throw DecodingError.keyNotFound(
                    CodingKeys.key,
                    DecodingError.Context(
                        codingPath: container.codingPath,
                        debugDescription: "No API key field found (expected one of: key/access/token/apiKey/value)"
                    )
                )
            }
            key = resolvedKey
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(type, forKey: .type)
            try container.encode(key, forKey: .key)
        }
    }

    let anthropic: OAuth?
    let openai: OAuth?
    /// When `openai` in auth.json is not a valid OAuth object, it may be stored
    /// as an API key object (e.g. `{"type":"apiKey","key":"sk-..."}`). This field
    /// captures that alternative representation so CodexProvider can still send
    /// `Authorization: Bearer <key>` without requiring OAuth or ~/.codex/auth.json.
    let openaiAPIKey: APIKey?
    let githubCopilot: OAuth?
    let openrouter: APIKey?
    let deepseek: APIKey?
    let kunavo: APIKey?
    let opencode: APIKey?
    let openCodeGo: APIKey?
    let kimiForCoding: APIKey?
    let minimaxCodingPlan: APIKey?
    let zaiCodingPlan: APIKey?
    let nanoGpt: APIKey?
    let synthetic: APIKey?
    let chutes: APIKey?

    enum CodingKeys: String, CodingKey {
        case anthropic, openai, openrouter, opencode, synthetic, chutes, deepseek, kunavo
        case openCodeGo = "opencode-go"
        case githubCopilot = "github-copilot"
        case kimiForCoding = "kimi-for-coding"
        case minimaxCodingPlan = "minimax-coding-plan"
        case zaiCodingPlan = "zai-coding-plan"
        case nanoGpt = "nano-gpt"
    }

    init(
        anthropic: OAuth?,
        openai: OAuth?,
        openaiAPIKey: APIKey?,
        githubCopilot: OAuth?,
        openrouter: APIKey?,
        deepseek: APIKey?,
        kunavo: APIKey? = nil,
        opencode: APIKey?,
        openCodeGo: APIKey?,
        kimiForCoding: APIKey?,
        minimaxCodingPlan: APIKey?,
        zaiCodingPlan: APIKey?,
        nanoGpt: APIKey?,
        synthetic: APIKey?,
        chutes: APIKey? = nil
    ) {
        self.anthropic = anthropic
        self.openai = openai
        self.openaiAPIKey = openaiAPIKey
        self.githubCopilot = githubCopilot
        self.openrouter = openrouter
        self.deepseek = deepseek
        self.kunavo = kunavo
        self.opencode = opencode
        self.openCodeGo = openCodeGo
        self.kimiForCoding = kimiForCoding
        self.minimaxCodingPlan = minimaxCodingPlan
        self.zaiCodingPlan = zaiCodingPlan
        self.nanoGpt = nanoGpt
        self.synthetic = synthetic
        self.chutes = chutes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        anthropic = Self.decodeLossyIfPresent(OAuth.self, from: container, forKey: .anthropic)
        openai = Self.decodeLossyIfPresent(OAuth.self, from: container, forKey: .openai)
        // When openai is not a valid OAuth object, try decoding it as an API key.
        openaiAPIKey = (openai == nil)
            ? Self.decodeLossyIfPresent(APIKey.self, from: container, forKey: .openai)
            : nil
        githubCopilot = Self.decodeLossyIfPresent(OAuth.self, from: container, forKey: .githubCopilot)
        openrouter = Self.decodeLossyIfPresent(APIKey.self, from: container, forKey: .openrouter)
        deepseek = Self.decodeLossyIfPresent(APIKey.self, from: container, forKey: .deepseek)
        kunavo = Self.decodeLossyIfPresent(APIKey.self, from: container, forKey: .kunavo)
        opencode = Self.decodeLossyIfPresent(APIKey.self, from: container, forKey: .opencode)
        openCodeGo = Self.decodeLossyIfPresent(APIKey.self, from: container, forKey: .openCodeGo)
        kimiForCoding = Self.decodeLossyIfPresent(APIKey.self, from: container, forKey: .kimiForCoding)
        minimaxCodingPlan = Self.decodeLossyIfPresent(APIKey.self, from: container, forKey: .minimaxCodingPlan)
        zaiCodingPlan = Self.decodeLossyIfPresent(APIKey.self, from: container, forKey: .zaiCodingPlan)
        nanoGpt = Self.decodeLossyIfPresent(APIKey.self, from: container, forKey: .nanoGpt)
        synthetic = Self.decodeLossyIfPresent(APIKey.self, from: container, forKey: .synthetic)
        chutes = Self.decodeLossyIfPresent(APIKey.self, from: container, forKey: .chutes)

        if anthropic == nil,
           openai == nil,
           openaiAPIKey == nil,
           githubCopilot == nil,
           openrouter == nil,
           deepseek == nil,
           kunavo == nil,
           opencode == nil,
           openCodeGo == nil,
           kimiForCoding == nil,
           minimaxCodingPlan == nil,
           zaiCodingPlan == nil,
           nanoGpt == nil,
           synthetic == nil,
           chutes == nil {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: container.codingPath,
                    debugDescription: "No valid OpenCode auth entries found"
                )
            )
        }
    }

    private static func decodeLossyIfPresent<T: Decodable>(
        _ type: T.Type,
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> T? {
        do {
            return try container.decodeIfPresent(T.self, forKey: key)
        } catch {
            return nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(anthropic, forKey: .anthropic)
        try container.encodeIfPresent(openai, forKey: .openai)
        // Encode openaiAPIKey only when OAuth openai is nil to avoid duplicate key
        if openai == nil { try container.encodeIfPresent(openaiAPIKey, forKey: .openai) }
        try container.encodeIfPresent(githubCopilot, forKey: .githubCopilot)
        try container.encodeIfPresent(openrouter, forKey: .openrouter)
        try container.encodeIfPresent(deepseek, forKey: .deepseek)
        try container.encodeIfPresent(kunavo, forKey: .kunavo)
        try container.encodeIfPresent(opencode, forKey: .opencode)
        try container.encodeIfPresent(openCodeGo, forKey: .openCodeGo)
        try container.encodeIfPresent(kimiForCoding, forKey: .kimiForCoding)
        try container.encodeIfPresent(minimaxCodingPlan, forKey: .minimaxCodingPlan)
        try container.encodeIfPresent(zaiCodingPlan, forKey: .zaiCodingPlan)
        try container.encodeIfPresent(nanoGpt, forKey: .nanoGpt)
        try container.encodeIfPresent(synthetic, forKey: .synthetic)
        try container.encodeIfPresent(chutes, forKey: .chutes)
    }
}

/// Codex CLI native auth structure for ~/.codex/auth.json
/// Different format from OpenCode auth - used as fallback when OpenCode has no OpenAI token
struct CodexAuth: Codable {
    struct Tokens: Codable {
        let accessToken: String?
        let accountId: String?
        let idToken: String?
        let refreshToken: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case accountId = "account_id"
            case idToken = "id_token"
            case refreshToken = "refresh_token"
        }
    }

    let openaiAPIKey: String?
    let tokens: Tokens?
    let lastRefresh: String?

    enum CodingKeys: String, CodingKey {
        case openaiAPIKey = "OPENAI_API_KEY"
        case tokens
        case lastRefresh = "last_refresh"
    }
}

/// codex-lb row payload from store.db/accounts table
struct CodexLBEncryptedAccount {
    let accountId: String?
    let chatGPTAccountId: String?
    let email: String?
    let planType: String?
    let status: String?
    let accessTokenEncrypted: Data
    let refreshTokenEncrypted: Data?
    let idTokenEncrypted: Data?
    let lastRefresh: String?
}

struct CodexCachedUsageWindow {
    let utilization: Double
    let resetsAt: Date?
    let label: String?
    let windowMs: Int?
}

struct CodexCachedUsageSnapshot {
    let fetchedAt: Date?
    let planType: String?
    let primary: CodexCachedUsageWindow?
    let secondary: CodexCachedUsageWindow?
    let sparkPrimary: CodexCachedUsageWindow?
    let sparkSecondary: CodexCachedUsageWindow?
    let creditsBalance: Double?
    let creditsUnlimited: Bool?
}

/// Auth source types for OpenAI (Codex) account discovery
enum OpenAIAuthSource {
    case opencodeAuth
    case openCodeMultiAuth
    case openCodeAnthropicAuthCodexCache
    case codexLB
    case codexAuth
}

enum OpenAICredentialType {
    case oauthBearer
    case apiKey
}

/// Unified OpenAI account model used by the provider layer
struct OpenAIAuthAccount {
    let accessToken: String
    let accountId: String?
    let externalUsageAccountId: String?
    let email: String?
    let authSource: String
    let sourceLabels: [String]
    let source: OpenAIAuthSource
    let credentialType: OpenAICredentialType
    let refreshToken: String?
    let expiresAt: Date?
    let idToken: String?
    let cachedCodexUsage: CodexCachedUsageSnapshot?
    let alternateAccounts: [OpenAIAuthAccount]
    /// ChatGPT workspace resolved while merging accounts. Only meaningful when `hasResolvedWorkspace`
    /// is set, so a merged account keeps the identity of every source that was folded into it.
    var workspaceId: String?
    var hasResolvedWorkspace = false

    init(
        accessToken: String,
        accountId: String?,
        externalUsageAccountId: String?,
        email: String?,
        authSource: String,
        sourceLabels: [String],
        source: OpenAIAuthSource,
        credentialType: OpenAICredentialType,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        idToken: String? = nil,
        cachedCodexUsage: CodexCachedUsageSnapshot? = nil,
        alternateAccounts: [OpenAIAuthAccount] = []
    ) {
        self.accessToken = accessToken
        self.accountId = accountId
        self.externalUsageAccountId = externalUsageAccountId
        self.email = email
        self.authSource = authSource
        self.sourceLabels = sourceLabels
        self.source = source
        self.credentialType = credentialType
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.idToken = idToken
        self.cachedCodexUsage = cachedCodexUsage
        self.alternateAccounts = alternateAccounts
    }
}

enum CodexEndpointMode: Equatable {
    case directChatGPT
    case external(usageURL: URL)
}

struct CodexEndpointConfiguration: Equatable {
    let mode: CodexEndpointMode
    let source: String
    let usesOpenAIProviderBaseURL: Bool

    var externalServiceDisplayName: String? {
        guard usesOpenAIProviderBaseURL,
              case .external(let usageURL) = mode,
              let host = usageURL.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty else {
            return nil
        }

        return Self.displayName(forExternalHost: host)
    }

    static func displayName(forExternalHost host: String) -> String {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercasedHost = trimmedHost.lowercased()
        if lowercasedHost.hasPrefix("codex.") {
            return "Codex" + String(trimmedHost.dropFirst("codex".count))
        }

        return trimmedHost
    }
}

/// Auth source types for Claude account discovery
enum ClaudeAuthSource {
    case opencodeAuth
    case claudeCodeConfig
    case claudeCodeKeychain
    case claudeLegacyCredentials
}

/// Unified Claude account model used by the provider layer
struct ClaudeAuthAccount {
    let accessToken: String
    let accountId: String?
    let email: String?
    let refreshToken: String?
    let expiresAt: Date?
    let authSource: String
    let sourceLabels: [String]
    let source: ClaudeAuthSource

    init(
        accessToken: String,
        accountId: String?,
        email: String?,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        authSource: String,
        sourceLabels: [String],
        source: ClaudeAuthSource
    ) {
        self.accessToken = accessToken
        self.accountId = accountId
        self.email = email
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.authSource = authSource
        self.sourceLabels = sourceLabels
        self.source = source
    }
}

/// Auth source types for GitHub Copilot token discovery
enum CopilotAuthSource: CustomStringConvertible {
    case opencodeAuth
    case copilotCliKeychain
    case vscodeHosts
    case vscodeApps

    var priority: Int {
        switch self {
        case .opencodeAuth:       return 3
        case .copilotCliKeychain: return 2
        case .vscodeHosts:        return 1
        case .vscodeApps:         return 0
        }
    }

    var description: String {
        switch self {
        case .opencodeAuth:
            return "opencodeAuth"
        case .copilotCliKeychain:
            return "copilotCliKeychain"
        case .vscodeHosts:
            return "vscodeHosts"
        case .vscodeApps:
            return "vscodeApps"
        }
    }
}

/// Unified GitHub Copilot token model used by the provider layer
struct CopilotAuthAccount {
    let accessToken: String
    let accountId: String?
    let login: String?
    let authSource: String
    let source: CopilotAuthSource
}

struct CopilotPlanInfo {
    let plan: String?
    let quotaResetDateUTC: Date?
    let quotaLimit: Int?
    let quotaRemaining: Int?
    let userId: String?
}

/// Antigravity Accounts structure for NoeFabris/opencode-antigravity-auth (~/.config/opencode/antigravity-accounts.json)
struct AntigravityAccounts: Codable {
    struct Account: Codable {
        let email: String?
        let refreshToken: String?
        let projectId: String?
        let managedProjectId: String?
        let enabled: Bool?
    }

    let version: Int?
    let accounts: [Account]
    let activeIndex: Int?
    let activeIndexByFamily: [String: Int]?
}

/// Auth source types for Gemini CLI token discovery
enum GeminiAuthSource: Equatable {
    /// NoeFabris/opencode-antigravity-auth (~/.config/opencode/antigravity-accounts.json)
    case antigravity
    /// jenslys/opencode-gemini-auth (OpenCode google OAuth credentials)
    case opencodeAuth
    /// Gemini CLI OAuth credentials (~/.gemini/oauth_creds.json)
    case oauthCreds
}

/// Unified Gemini account model used by the provider layer
struct GeminiAuthAccount {
    let index: Int
    let accountId: String?
    let email: String?
    let refreshToken: String
    let projectId: String
    let authSource: String
    let sourceLabels: [String]
    let clientId: String
    let clientSecret: String
    let source: GeminiAuthSource
}

enum GeminiProjectPolicy {
    static let fallbackProjectId = "default"

    static func resolve(primary: String?, fallback: String? = nil) -> String {
        firstNonEmpty([primary, fallback]) ?? fallbackProjectId
    }

    static func resolveStandalone(
        projectId: String?,
        quotaProjectId: String?,
        environmentProjectId: String?
    ) -> String {
        firstNonEmpty([projectId, quotaProjectId, environmentProjectId]) ?? fallbackProjectId
    }

    private static func firstNonEmpty(_ candidates: [String?]) -> String? {
        candidates.lazy.compactMap { candidate in
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }.first
    }
}

enum GeminiOAuthRefreshError: LocalizedError, Equatable {
    case invalidResponse
    case rejected(statusCode: Int, code: String?, message: String?)
    case invalidTokenResponse
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Invalid OAuth response"
        case .rejected(let statusCode, let code, let message):
            let detail = message ?? code ?? "Unknown OAuth error"
            return "OAuth token refresh returned HTTP \(statusCode): \(detail)"
        case .invalidTokenResponse:
            return "OAuth token response did not contain a valid access token"
        case .transport(let message):
            return "OAuth token refresh failed: \(message)"
        }
    }

    var isClientMismatch: Bool {
        guard case .rejected(let statusCode, let code, _) = self,
              let normalizedCode = code?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return false
        }

        switch (statusCode, normalizedCode) {
        case (400, "invalid_client"),
             (400, "unauthorized_client"),
             (401, "invalid_client"),
             (401, "unauthorized_client"),
             (401, "unauthorized"):
            return true
        default:
            return false
        }
    }
}

enum GeminiOAuthRetryPolicy {
    static func shouldRetryWithGeminiCLIClient(
        source: GeminiAuthSource,
        error: GeminiOAuthRefreshError
    ) -> Bool {
        source == .opencodeAuth && error.isClientMismatch
    }
}

/// Minimal OpenCode auth payload for jenslys/opencode-gemini-auth stored under "google"
struct OpenCodeGeminiAuthContainer: Decodable {
    let google: GeminiOAuthAuth?
}

/// Gemini OAuth payload from the OpenCode credential store.
struct GeminiOAuthAuth: Decodable {
    let type: String?
    let refresh: String?
    let access: String?
    let expires: Int64?

    enum CodingKeys: String, CodingKey {
        case type, refresh, access, expires
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try? container.decode(String.self, forKey: .type)
        refresh = try? container.decode(String.self, forKey: .refresh)
        access = try? container.decode(String.self, forKey: .access)

        if let expiresValue = try? container.decode(Int64.self, forKey: .expires) {
            expires = expiresValue
        } else if let expiresValue = try? container.decode(Double.self, forKey: .expires) {
            expires = Int64(expiresValue)
        } else if let expiresValue = try? container.decode(String.self, forKey: .expires),
                  let numericValue = Int64(expiresValue) {
            expires = numericValue
        } else {
            expires = nil
        }
    }
}

/// Gemini CLI OAuth credentials from ~/.gemini/oauth_creds.json
struct GeminiOAuthCreds: Decodable {
    let expiryDate: Int64?
    let tokenType: String?
    let accessToken: String?
    let refreshToken: String?
    let scope: String?
    let idToken: String?
    let projectId: String?
    let quotaProjectId: String?

    enum CodingKeys: String, CodingKey {
        case expiryDate = "expiry_date"
        case tokenType = "token_type"
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case scope
        case idToken = "id_token"
        case projectId = "project_id"
        case quotaProjectId = "quota_project_id"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try? container.decode(Int64.self, forKey: .expiryDate) {
            expiryDate = value
        } else if let value = try? container.decode(Double.self, forKey: .expiryDate) {
            expiryDate = Int64(value)
        } else if let value = try? container.decode(String.self, forKey: .expiryDate),
                  let numeric = Int64(value.trimmingCharacters(in: .whitespacesAndNewlines)) {
            expiryDate = numeric
        } else {
            expiryDate = nil
        }

        tokenType = try? container.decode(String.self, forKey: .tokenType)
        accessToken = try? container.decode(String.self, forKey: .accessToken)
        refreshToken = try? container.decode(String.self, forKey: .refreshToken)
        scope = try? container.decode(String.self, forKey: .scope)
        idToken = try? container.decode(String.self, forKey: .idToken)
        projectId = try? container.decode(String.self, forKey: .projectId)
        quotaProjectId = try? container.decode(String.self, forKey: .quotaProjectId)
    }
}

private struct GeminiIDTokenPayload: Decodable {
    let sub: String?
    let email: String?
    let audience: String?

    enum CodingKeys: String, CodingKey {
        case sub
        case email
        case aud
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sub = try? container.decode(String.self, forKey: .sub)
        email = try? container.decode(String.self, forKey: .email)

        if let aud = try? container.decode(String.self, forKey: .aud) {
            audience = aud
        } else if let audArray = try? container.decode([String].self, forKey: .aud) {
            audience = audArray.first
        } else {
            audience = nil
        }
    }
}

private struct OpenAIIDTokenPayload: Decodable {
    let email: String?
}

private struct OpenAIAccessTokenPayload: Decodable {
    struct AuthClaims: Decodable {
        let chatGPTAccountId: String?

        enum CodingKeys: String, CodingKey {
            case chatGPTAccountId = "chatgpt_account_id"
        }
    }

    struct ProfileClaims: Decodable {
        let email: String?
    }

    let auth: AuthClaims?
    let profile: ProfileClaims?
    let exp: Double?

    enum CodingKeys: String, CodingKey {
        case auth = "https://api.openai.com/auth"
        case profile = "https://api.openai.com/profile"
        case exp
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        auth = try container.decodeIfPresent(AuthClaims.self, forKey: .auth)
        profile = try container.decodeIfPresent(ProfileClaims.self, forKey: .profile)
        exp = try? container.decode(Double.self, forKey: .exp)
    }
}

/// Gemini OAuth token response structure
struct GeminiTokenResponse: Codable {
    let access_token: String
    let expires_in: Int
    let token_type: String?
}

private struct GeminiOAuthErrorResponse: Decodable {
    let error: String?
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - TokenManager Singleton

final class TokenManager: @unchecked Sendable {
    static let shared = TokenManager()
    
    /// Serial queue for thread-safe file access
    private let queue = DispatchQueue(label: "com.opencodeproviders.TokenManager")
    
    /// Cached auth data with timestamp
    private var cachedAuth: OpenCodeAuth?
    private var cacheTimestamp: Date?
    private let cacheValiditySeconds: TimeInterval = 30 // Cache for 30 seconds
    
    /// Cached antigravity accounts
    private var cachedAntigravityAccounts: AntigravityAccounts?
    private var antigravityCacheTimestamp: Date?
    
    /// Cached Gemini OAuth auth payload from OpenCode.
    private var cachedGeminiOAuthAuth: GeminiOAuthAuth?
    private var geminiOAuthCacheTimestamp: Date?

    /// Path of the OpenCode store where Gemini OAuth auth was found.
    private(set) var lastFoundGeminiOAuthPath: URL?

    /// Cached Gemini OAuth creds payload (~/.gemini/oauth_creds.json)
    private var cachedGeminiOAuthCreds: GeminiOAuthCreds?
    private var geminiOAuthCredsCacheTimestamp: Date?

    /// Path where Gemini oauth_creds.json was found
    private(set) var lastFoundGeminiOAuthCredsPath: URL?

    /// Cached Claude accounts (OpenCode + Claude Code)
    private var cachedClaudeAccounts: [ClaudeAuthAccount]?
    private var claudeAccountsCacheTimestamp: Date?

    /// Cached oc-chatgpt-multi-auth OpenAI accounts
    private var cachedOpenCodeMultiAuthAccounts: [OpenAIAuthAccount]?
    private var openCodeMultiAuthAccountsCacheTimestamp: Date?

    /// Paths where oc-chatgpt-multi-auth account files were found
    private(set) var lastFoundOpenCodeMultiAuthPaths: [URL] = []

    /// Cached opencode-anthropic-auth Codex usage accounts
    private var cachedOpenCodeAnthropicCodexAccounts: [OpenAIAuthAccount]?
    private var openCodeAnthropicCodexAccountsCacheTimestamp: Date?

    /// Paths where opencode-anthropic-auth Codex account files were found
    private(set) var lastFoundOpenCodeAnthropicCodexAccountPaths: [URL] = []

    /// Cached GitHub Copilot token accounts (OpenCode + VS Code)
    private var cachedCopilotAccounts: [CopilotAuthAccount]?
    private var copilotAccountsCacheTimestamp: Date?

    /// Cached OpenCode config JSON (opencode.json)
    private var cachedOpenCodeConfigJSON: [String: Any]?
    private var openCodeConfigCacheTimestamp: Date?

    /// Path where opencode.json was found
    private(set) var lastFoundOpenCodeConfigPath: URL?

    /// Cached fallback search key JSON (search-keys.json)
    private var cachedSearchKeysJSON: [String: Any]?
    private var searchKeysCacheTimestamp: Date?

    /// Path where search-keys.json was found
    private(set) var lastFoundSearchKeysPath: URL?

    private let homeDirectory: URL
    private let environmentOverride: [String: String]?
    private let systemCodexLBDirectory: URL?

    private var credentialEnvironment: [String: String] {
        environmentOverride ?? ProcessInfo.processInfo.environment
    }

    init(homeDirectory: URL? = nil, environment: [String: String]? = nil) {
        self.homeDirectory = homeDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        self.environmentOverride = environment
        self.systemCodexLBDirectory = homeDirectory == nil
            ? URL(fileURLWithPath: "/var/lib/codex-lb", isDirectory: true) : nil
        logger.info("TokenManager initialized")
    }

    // MARK: - OpenCode Auth File Reading

    private func buildOpenCodeFilePaths(
        envVarName: String,
        envRelativePathComponents: [String],
        fallbackRelativePathComponents: [[String]]
    ) -> [URL] {
        var candidates: [URL] = []

        if let envBasePath = credentialEnvironment[envVarName],
           !envBasePath.isEmpty {
            let envURL = envRelativePathComponents.reduce(URL(fileURLWithPath: envBasePath)) { partial, component in
                partial.appendingPathComponent(component)
            }
            candidates.append(envURL)
        }

        for relativeComponents in fallbackRelativePathComponents {
            let fallbackURL = relativeComponents.reduce(homeDirectory) { partial, component in
                partial.appendingPathComponent(component)
            }
            candidates.append(fallbackURL)
        }

        var deduped: [URL] = []
        var visited = Set<String>()
        for candidate in candidates {
            let normalizedPath = candidate.standardizedFileURL.path
            if visited.insert(normalizedPath).inserted {
                deduped.append(candidate)
            }
        }
        return deduped
    }

    /// Possible auth.json locations in priority order:
    /// 1. $XDG_DATA_HOME/opencode/auth.json (if XDG_DATA_HOME is set)
    /// 2. ~/.local/share/opencode/auth.json (XDG default, used by OpenCode)
    /// 3. ~/Library/Application Support/opencode/auth.json (macOS convention fallback)
    func getAuthFilePaths() -> [URL] {
        return buildOpenCodeFilePaths(
            envVarName: "XDG_DATA_HOME",
            envRelativePathComponents: ["opencode", "auth.json"],
            fallbackRelativePathComponents: [
                [".local", "share", "opencode", "auth.json"],
                ["Library", "Application Support", "opencode", "auth.json"]
            ]
        )
    }

    /// Resolves OPENCODE_DB relative to the OpenCode data directory unless it is absolute.
    func getOpenCodeDatabasePath() -> URL {
        let environment = credentialEnvironment
        let dataHome = normalizedNonEmpty(environment["XDG_DATA_HOME"])
            .map { URL(fileURLWithPath: $0) }
            ?? homeDirectory.appendingPathComponent(".local/share")
        let dataDirectory = dataHome.appendingPathComponent("opencode")
        let configured = normalizedNonEmpty(environment["OPENCODE_DB"]) ?? "opencode.db"
        if configured.hasPrefix("/") {
            return URL(fileURLWithPath: configured)
        }
        return dataDirectory.appendingPathComponent(configured)
    }

    private func getOpenCodeAuthStores() -> [(url: URL, isDatabase: Bool)] {
        let databasePath = getOpenCodeDatabasePath()
        if FileManager.default.fileExists(atPath: databasePath.path) {
            // V1 also has opencode.db, but keeps credentials in auth.json.
            // Only a successful schema probe may enable the legacy fallback.
            var database: OpaquePointer?
            defer { sqlite3_close(database) }
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            if FileManager.default.isReadableFile(atPath: databasePath.path),
               sqlite3_open_v2(databasePath.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK {
                sqlite3_busy_timeout(database, 1000)
                let query = "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'credential'"
                if sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK,
                   sqlite3_step(statement) == SQLITE_DONE {
                    logger.info("OpenCode database has no credential table; using legacy auth discovery")
                    return getAuthFilePaths().map { ($0, false) }
                }
            }
            return [(databasePath, true)]
        }
        return getAuthFilePaths().map { ($0, false) }
    }

    private func readOpenCodeAuthData(at path: URL, isDatabase: Bool) throws -> Data {
        guard isDatabase else {
            return try Data(contentsOf: path)
        }
        var database: OpaquePointer?
        let status = sqlite3_open_v2(path.path, &database, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(database) }
        guard status == SQLITE_OK else {
            throw NSError(domain: "OpenCodeCredentials", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))
            ])
        }
        sqlite3_busy_timeout(database, 1000)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let query = """
        SELECT integration_id, value FROM credential
        WHERE integration_id IS NOT NULL
        ORDER BY integration_id, active DESC, time_updated DESC
        """
        let prepared = sqlite3_prepare_v2(database, query, -1, &statement, nil)
        guard prepared == SQLITE_OK else {
            throw NSError(domain: "OpenCodeCredentials", code: Int(prepared), userInfo: [
                NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))
            ])
        }
        var entries: [String: Any] = [:]
        var selected = Set<String>()
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            if let idText = sqlite3_column_text(statement, 0) {
                let integrationID = String(cString: idText)
                if selected.insert(integrationID).inserted {
                    guard let valueText = sqlite3_column_text(statement, 1),
                          var value = (try? JSONSerialization.jsonObject(
                            with: Data(String(cString: valueText).utf8)
                          )) as? [String: Any] else {
                        logger.warning("Ignoring OpenCode credential for \(integrationID): invalid JSON object")
                        step = sqlite3_step(statement)
                        continue
                    }
                    switch value["type"] as? String {
                    case "oauth":
                        if let metadata = value["metadata"] as? [String: Any] {
                            if let accountID = metadata["accountID"] as? String, !accountID.isEmpty {
                                value["accountId"] = accountID
                            }
                        }
                        entries[integrationID] = value
                    case "key":
                        value["type"] = "api"
                        entries[integrationID] = value
                    default:
                        logger.warning("Ignoring OpenCode credential for \(integrationID): unsupported credential type")
                    }
                }
            }
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else {
            throw NSError(domain: "OpenCodeCredentials", code: Int(step), userInfo: [
                NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))
            ])
        }
        logger.info("Loaded OpenCode credential database: \(entries.count) integrations")
        return try JSONSerialization.data(withJSONObject: entries)
    }

    func openCodeAuthStoreDiagnostics() -> [String] {
        let hasAuth = readOpenCodeAuth() != nil
        let hasGoogle = readGeminiOAuthAuth() != nil
        let (authPath, googlePath) = queue.sync {
            (hasAuth ? lastFoundAuthPath : nil, hasGoogle ? lastFoundGeminiOAuthPath : nil)
        }
        let environment = ProcessInfo.processInfo.environment
        var lines = [
            "[XDG_DATA_HOME] \(environment["XDG_DATA_HOME"] ?? "NOT SET")",
            "[OPENCODE_DB] \(environment["OPENCODE_DB"] ?? "NOT SET")",
            "[Database path] \(getOpenCodeDatabasePath().path)"
        ]
        for store in getOpenCodeAuthStores() {
            let path = store.url
            guard FileManager.default.fileExists(atPath: path.path) else {
                lines.append("[NOT FOUND] \(path.path)")
                continue
            }
            guard FileManager.default.isReadableFile(atPath: path.path),
                  (try? readOpenCodeAuthData(at: path, isDatabase: store.isDatabase)) != nil else {
                lines.append("[UNREADABLE] \(path.path)")
                continue
            }
            let isActive = path == authPath || path == googlePath
            lines.append("[\(isActive ? "ACTIVE" : "READABLE")] \(path.path)")
        }
        lines.append("[OpenCode providers] \(authPath.map { "Using: " + $0.path } ?? "NO USABLE CREDENTIALS")")
        lines.append("[Gemini OAuth] \(googlePath.map { "Using: " + $0.path } ?? "NO USABLE CREDENTIALS")")
        if authPath == nil && googlePath == nil {
            lines.append("[Result] NO USABLE OPENCODE CREDENTIALS FOUND")
        }
        return lines
    }

    /// Possible opencode.json/opencode.jsonc locations in priority order.
    /// For each directory, opencode.jsonc is preferred over opencode.json
    /// (matching copilothydra behavior):
    /// 1. $XDG_CONFIG_HOME/opencode/opencode.jsonc (if XDG_CONFIG_HOME is set)
    /// 2. $XDG_CONFIG_HOME/opencode/opencode.json  (if XDG_CONFIG_HOME is set)
    /// 3. ~/.config/opencode/opencode.jsonc (XDG default on macOS/Linux)
    /// 4. ~/.config/opencode/opencode.json  (XDG default on macOS/Linux)
    /// 5. ~/.local/share/opencode/opencode.jsonc (fallback)
    /// 6. ~/.local/share/opencode/opencode.json  (fallback)
    /// 7. ~/Library/Application Support/opencode/opencode.jsonc (macOS fallback)
    /// 8. ~/Library/Application Support/opencode/opencode.json  (macOS fallback)
    func getOpenCodeConfigFilePaths() -> [URL] {
        let jsoncPaths = buildOpenCodeFilePaths(
            envVarName: "XDG_CONFIG_HOME",
            envRelativePathComponents: ["opencode", "opencode.jsonc"],
            fallbackRelativePathComponents: [
                [".config", "opencode", "opencode.jsonc"],
                [".local", "share", "opencode", "opencode.jsonc"],
                ["Library", "Application Support", "opencode", "opencode.jsonc"]
            ]
        )
        let jsonPaths = buildOpenCodeFilePaths(
            envVarName: "XDG_CONFIG_HOME",
            envRelativePathComponents: ["opencode", "opencode.json"],
            fallbackRelativePathComponents: [
                [".config", "opencode", "opencode.json"],
                [".local", "share", "opencode", "opencode.json"],
                ["Library", "Application Support", "opencode", "opencode.json"]
            ]
        )

        assert(
            jsoncPaths.count == jsonPaths.count,
            "OpenCode jsonc/json path arrays must remain equal length for correct interleaving"
        )

        return zip(jsoncPaths, jsonPaths).flatMap { [$0, $1] }
    }

    /// Possible search-keys.json locations in priority order:
    /// 1. $XDG_CONFIG_HOME/opencode/search-keys.json (if XDG_CONFIG_HOME is set)
    /// 2. ~/.config/opencode/search-keys.json (XDG default on macOS/Linux)
    /// 3. ~/.local/share/opencode/search-keys.json (fallback)
    /// 4. ~/Library/Application Support/opencode/search-keys.json (macOS fallback)
    func getSearchKeyFilePaths() -> [URL] {
        return buildOpenCodeFilePaths(
            envVarName: "XDG_CONFIG_HOME",
            envRelativePathComponents: ["opencode", "search-keys.json"],
            fallbackRelativePathComponents: [
                [".config", "opencode", "search-keys.json"],
                [".local", "share", "opencode", "search-keys.json"],
                ["Library", "Application Support", "opencode", "search-keys.json"]
            ]
        )
    }

    private func readJSONDictionaryAllowingComments(
        from paths: [URL],
        cache: inout [String: Any]?,
        timestamp: inout Date?,
        foundPath: inout URL?,
        warningPrefix: String
    ) -> [String: Any]? {
        if let cache,
           let timestamp,
           Date().timeIntervalSince(timestamp) < cacheValiditySeconds {
            return cache
        }

        let fileManager = FileManager.default
        for candidatePath in paths {
            guard fileManager.fileExists(atPath: candidatePath.path) else {
                continue
            }
            guard fileManager.isReadableFile(atPath: candidatePath.path) else {
                logger.warning("\(warningPrefix) file not readable at \(candidatePath.path)")
                continue
            }

            do {
                let data = try Data(contentsOf: candidatePath)
                let normalizedData = stripJSONComments(from: data)
                let jsonObject = try JSONSerialization.jsonObject(with: normalizedData)
                guard let dict = jsonObject as? [String: Any] else {
                    logger.warning("\(warningPrefix) is not a JSON object at \(candidatePath.path)")
                    continue
                }

                foundPath = candidatePath
                cache = dict
                timestamp = Date()
                return dict
            } catch {
                logger.warning("Failed to parse \(warningPrefix) at \(candidatePath.path): \(error.localizedDescription)")
            }
        }

        foundPath = nil
        cache = nil
        timestamp = nil
        return nil
    }

    private func readOpenCodeConfigJSON() -> [String: Any]? {
        return queue.sync {
            return readJSONDictionaryAllowingComments(
                from: getOpenCodeConfigFilePaths(),
                cache: &cachedOpenCodeConfigJSON,
                timestamp: &openCodeConfigCacheTimestamp,
                foundPath: &lastFoundOpenCodeConfigPath,
                warningPrefix: "OpenCode config"
            )
        }
    }

    private func readSearchKeysJSON() -> [String: Any]? {
        return queue.sync {
            return readJSONDictionaryAllowingComments(
                from: getSearchKeyFilePaths(),
                cache: &cachedSearchKeysJSON,
                timestamp: &searchKeysCacheTimestamp,
                foundPath: &lastFoundSearchKeysPath,
                warningPrefix: "Search keys config"
            )
        }
    }

    func stripJSONComments(from data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8) else {
            return data
        }

        enum State {
            case normal
            case string
            case lineComment
            case blockComment
        }

        var result = String()
        result.reserveCapacity(text.count)

        var state: State = .normal
        var isEscaped = false
        let characters = Array(text)
        var index = 0

        while index < characters.count {
            let current = characters[index]
            let next = index + 1 < characters.count ? characters[index + 1] : nil

            switch state {
            case .normal:
                if current == "/", next == "/" {
                    state = .lineComment
                    index += 2
                    continue
                }
                if current == "/", next == "*" {
                    state = .blockComment
                    index += 2
                    continue
                }
                result.append(current)
                if current == "\"" {
                    state = .string
                    isEscaped = false
                }

            case .string:
                result.append(current)
                if isEscaped {
                    isEscaped = false
                } else if current == "\\" {
                    isEscaped = true
                } else if current == "\"" {
                    state = .normal
                }

            case .lineComment:
                if current == "\n" || current == "\r" {
                    result.append(current)
                    state = .normal
                }

            case .blockComment:
                if current == "*", next == "/" {
                    state = .normal
                    index += 2
                    continue
                }
                if current == "\n" || current == "\r" {
                    result.append(current)
                }
            }

            index += 1
        }

        return Data(result.utf8)
    }

    private func resolveConfigValue(_ rawValue: String?) -> String? {
        guard var value = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }

        if value.hasPrefix("Bearer ") {
            value = String(value.dropFirst("Bearer ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if value.hasPrefix("{env:"), value.hasSuffix("}") {
            let start = value.index(value.startIndex, offsetBy: 5)
            let end = value.index(before: value.endIndex)
            let envName = String(value[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !envName.isEmpty else { return nil }
            let envValue = ProcessInfo.processInfo.environment[envName]?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (envValue?.isEmpty == false) ? envValue : nil
        }

        return value.isEmpty ? nil : value
    }

    private func nestedString(
        in dictionary: [String: Any],
        path: [String]
    ) -> String? {
        guard !path.isEmpty else { return nil }
        var current: Any = dictionary
        for key in path {
            guard let nested = current as? [String: Any], let next = nested[key] else {
                return nil
            }
            current = next
        }
        return current as? String
    }

    private func hasPlugin(named pluginIdentifier: String, in configDictionary: [String: Any]) -> Bool {
        guard let plugins = valueForNormalizedKey("plugin", in: configDictionary) as? [Any] else {
            return false
        }

        for plugin in plugins {
            guard let rawPlugin = plugin as? String else { continue }
            if rawPlugin.range(of: pluginIdentifier, options: .caseInsensitive) != nil {
                return true
            }
        }
        return false
    }

    func codexEndpointConfiguration(
        from configDictionary: [String: Any]?,
        sourcePath: String? = nil
    ) -> CodexEndpointConfiguration {
        let defaultConfiguration = CodexEndpointConfiguration(
            mode: .directChatGPT,
            source: "Default ChatGPT usage endpoint",
            usesOpenAIProviderBaseURL: false
        )

        guard let configDictionary else {
            return defaultConfiguration
        }

        if let explicitUsageURL = resolveConfigValue(
            nestedString(in: configDictionary, path: ["opencode-bar", "codex", "usageURL"])
        ) {
            if let resolvedURL = URL(string: explicitUsageURL),
               let scheme = resolvedURL.scheme?.lowercased(),
               scheme == "http" || scheme == "https",
               resolvedURL.host != nil {
                return CodexEndpointConfiguration(
                    mode: .external(usageURL: resolvedURL),
                    source: sourcePath ?? "opencode-bar.codex.usageURL",
                    usesOpenAIProviderBaseURL: false
                )
            }

            logger.warning(
                "Ignoring invalid Codex usage URL override '\(explicitUsageURL, privacy: .public)' from \(sourcePath ?? "opencode-bar.codex.usageURL", privacy: .public)"
            )
        }

        if hasPlugin(named: "oc-chatgpt-multi-auth", in: configDictionary) {
            return CodexEndpointConfiguration(
                mode: .directChatGPT,
                source: "oc-chatgpt-multi-auth direct ChatGPT usage endpoint",
                usesOpenAIProviderBaseURL: false
            )
        }

        if let baseURLString = resolveConfigValue(
            nestedString(in: configDictionary, path: ["provider", "openai", "options", "baseURL"])
        ) {
            if let baseURL = URL(string: baseURLString),
               let scheme = baseURL.scheme?.lowercased(),
               scheme == "http" || scheme == "https",
               let host = baseURL.host {
                var components = URLComponents()
                components.scheme = scheme
                components.host = host
                components.port = baseURL.port
                components.path = "/api/codex/usage"

                if let usageURL = components.url {
                    return CodexEndpointConfiguration(
                        mode: .external(usageURL: usageURL),
                        source: sourcePath ?? "provider.openai.options.baseURL",
                        usesOpenAIProviderBaseURL: true
                    )
                }
            }

            logger.warning(
                "Ignoring invalid OpenAI base URL '\(baseURLString, privacy: .public)' from \(sourcePath ?? "provider.openai.options.baseURL", privacy: .public)"
            )
        }

        return defaultConfiguration
    }

    func getCodexEndpointConfiguration() -> CodexEndpointConfiguration {
        let config = readOpenCodeConfigJSON()
        return codexEndpointConfiguration(
            from: config,
            sourcePath: lastFoundOpenCodeConfigPath?.path
        )
    }

    func getOpenAIProviderAPIKeyWithSource() -> (key: String, source: String)? {
        let config = readOpenCodeConfigJSON()
        guard let config,
              let apiKey = resolveConfigValue(
                nestedString(in: config, path: ["provider", "openai", "options", "apiKey"])
              ) else {
            return nil
        }

        return (apiKey, lastFoundOpenCodeConfigPath?.path ?? "provider.openai.options.apiKey")
    }

    private struct SearchAPIKeyLookupSource {
        let dictionary: [String: Any]?
        let sourcePath: String?
        let paths: [[String]]
        let fallbackSourceName: String
    }

    private func resolvedSearchAPIKey(
        configSource: SearchAPIKeyLookupSource,
        searchKeysSource: SearchAPIKeyLookupSource,
        directEnvironmentVariable: String
    ) -> (key: String, source: String)? {
        if let configDictionary = configSource.dictionary {
            for path in configSource.paths {
                if let resolved = resolveConfigValue(nestedString(in: configDictionary, path: path)) {
                    return (resolved, configSource.sourcePath ?? configSource.fallbackSourceName)
                }
            }
        }

        if let searchKeysDictionary = searchKeysSource.dictionary {
            for path in searchKeysSource.paths {
                if let resolved = resolveConfigValue(nestedString(in: searchKeysDictionary, path: path)) {
                    return (resolved, searchKeysSource.sourcePath ?? searchKeysSource.fallbackSourceName)
                }
            }
        }

        if let envValue = ProcessInfo.processInfo.environment[directEnvironmentVariable],
           let resolved = resolveConfigValue(envValue) {
            return (resolved, "Environment variable \(directEnvironmentVariable)")
        }

        return nil
    }

    /// Returns the path of the loaded OpenCode credential store, or nil if not found.
    /// Useful for displaying in UI to help users troubleshoot
    private(set) var lastFoundAuthPath: URL?

    var openCodeAuthSourceLabel: String {
        queue.sync { lastFoundAuthPath?.path ?? "OpenCode" }
    }

    /// Thread-safe read of OpenCode auth tokens with caching
    func readOpenCodeAuth() -> OpenCodeAuth? {
        return queue.sync {
            // Return cached data if still valid
            if let cached = cachedAuth,
               let timestamp = cacheTimestamp,
               Date().timeIntervalSince(timestamp) < cacheValiditySeconds {
                return cached
            }
            
            let fileManager = FileManager.default
            let stores = getOpenCodeAuthStores()
            
            for store in stores {
                let authPath = store.url
                guard fileManager.fileExists(atPath: authPath.path) else {
                    continue
                }
                guard fileManager.isReadableFile(atPath: authPath.path) else {
                    logger.warning("Auth file not readable at \(authPath.path)")
                    continue
                }
                
                do {
                    let data = try readOpenCodeAuthData(at: authPath, isDatabase: store.isDatabase)
                    let auth = try JSONDecoder().decode(OpenCodeAuth.self, from: data)
                    lastFoundAuthPath = authPath
                    cachedAuth = auth
                    cacheTimestamp = Date()
                    logger.info("Successfully loaded OpenCode auth from: \(authPath.path)")
                    return auth
                } catch {
                    logger.warning("Failed to parse auth at \(authPath.path): \(error.localizedDescription)")
                    continue
                }
            }
            
            lastFoundAuthPath = nil
            cachedAuth = nil
            cacheTimestamp = nil
            logger.error("No valid OpenCode credentials found")
            return nil
        }
    }

    func clearOpenCodeAuthCacheForTesting() {
        queue.sync {
            cachedAuth = nil
            cacheTimestamp = nil
            lastFoundAuthPath = nil
            cachedGeminiOAuthAuth = nil
            geminiOAuthCacheTimestamp = nil
            lastFoundGeminiOAuthPath = nil
            cachedOpenCodeAnthropicCodexAccounts = nil
            openCodeAnthropicCodexAccountsCacheTimestamp = nil
            lastFoundOpenCodeAnthropicCodexAccountPaths = []
        }
    }

    // MARK: - Codex Native Auth File Reading

    private var cachedCodexAuth: CodexAuth?
    private var codexCacheTimestamp: Date?
    private var cachedCodexLBAccounts: [OpenAIAuthAccount]?
    private var codexLBCacheTimestamp: Date?
    private(set) var lastFoundCodexLBStorePath: URL?
    private(set) var lastFoundCodexLBKeyPath: URL?

    func readCodexAuth() -> CodexAuth? {
        return queue.sync {
            if let cached = cachedCodexAuth,
               let timestamp = codexCacheTimestamp,
               Date().timeIntervalSince(timestamp) < cacheValiditySeconds {
                return cached
            }

            let codexAuthPath = homeDirectory
                .appendingPathComponent(".codex")
                .appendingPathComponent("auth.json")

            let fileManager = FileManager.default
            guard fileManager.fileExists(atPath: codexAuthPath.path) else {
                return nil
            }
            guard fileManager.isReadableFile(atPath: codexAuthPath.path) else {
                logger.warning("Codex auth file not readable at \(codexAuthPath.path)")
                return nil
            }

            do {
                let data = try Data(contentsOf: codexAuthPath)
                let auth = try JSONDecoder().decode(CodexAuth.self, from: data)
                cachedCodexAuth = auth
                codexCacheTimestamp = Date()
                logger.info("Successfully loaded Codex native auth from: \(codexAuthPath.path)")
                return auth
            } catch {
                logger.warning("Failed to parse Codex auth at \(codexAuthPath.path): \(error.localizedDescription)")
                return nil
            }
        }
    }

    // MARK: - codex-lb SQLite Account Discovery

    private enum CodexLBError: LocalizedError {
        case invalidFernetKey
        case invalidFernetToken
        case invalidFernetSignature
        case sqliteOpenFailed
        case sqlitePrepareFailed(String)
        case sqliteStepFailed(Int32)
        case aesDecryptFailed(Int32)
        case invalidDecryptedToken

        var errorDescription: String? {
            switch self {
            case .invalidFernetKey:
                return "Invalid codex-lb Fernet key"
            case .invalidFernetToken:
                return "Invalid codex-lb Fernet token"
            case .invalidFernetSignature:
                return "Invalid codex-lb Fernet signature"
            case .sqliteOpenFailed:
                return "Failed to open codex-lb SQLite database"
            case .sqlitePrepareFailed(let message):
                return "Failed to prepare codex-lb SQLite query: \(message)"
            case .sqliteStepFailed(let status):
                return "Failed to read codex-lb SQLite rows (status \(status))"
            case .aesDecryptFailed(let status):
                return "codex-lb AES decryption failed (status \(status))"
            case .invalidDecryptedToken:
                return "codex-lb decrypted token is empty or invalid"
            }
        }
    }

    private struct CodexLBStoragePaths {
        let databaseURL: URL
        let keyURL: URL
    }

    private func codexLBStorageCandidates() -> [CodexLBStoragePaths] {
        var basePaths: [URL] = []
        if let customHome = credentialEnvironment["CODEX_LB_HOME"],
           !customHome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            basePaths.append(URL(fileURLWithPath: customHome, isDirectory: true))
        }

        basePaths.append(homeDirectory.appendingPathComponent(".codex-lb", isDirectory: true))
        if let systemCodexLBDirectory {
            basePaths.append(systemCodexLBDirectory)
        }

        var visited = Set<String>()
        return basePaths.compactMap { baseURL in
            let normalizedBase = baseURL.standardizedFileURL.path
            guard visited.insert(normalizedBase).inserted else {
                return nil
            }
            return CodexLBStoragePaths(
                databaseURL: baseURL.appendingPathComponent("store.db"),
                keyURL: baseURL.appendingPathComponent("encryption.key")
            )
        }
    }

    private func sqliteColumnString(_ statement: OpaquePointer?, index: Int32) -> String? {
        let type = sqlite3_column_type(statement, index)
        switch type {
        case SQLITE_NULL:
            return nil
        case SQLITE_INTEGER:
            return String(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT:
            return String(sqlite3_column_double(statement, index))
        case SQLITE_TEXT:
            guard let textPointer = sqlite3_column_text(statement, index) else { return nil }
            let value = String(cString: textPointer).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        default:
            if let data = sqliteColumnData(statement, index: index),
               let string = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !string.isEmpty {
                return string
            }
            return nil
        }
    }

    private func sqliteColumnData(_ statement: OpaquePointer?, index: Int32) -> Data? {
        let type = sqlite3_column_type(statement, index)
        switch type {
        case SQLITE_NULL:
            return nil
        case SQLITE_BLOB:
            guard let blobPointer = sqlite3_column_blob(statement, index) else { return nil }
            let length = Int(sqlite3_column_bytes(statement, index))
            guard length > 0 else { return nil }
            return Data(bytes: blobPointer, count: length)
        case SQLITE_TEXT:
            guard let textPointer = sqlite3_column_text(statement, index) else { return nil }
            return String(cString: textPointer).data(using: .utf8)
        default:
            return nil
        }
    }

    private func queryCodexLBEncryptedAccounts(databaseURL: URL) throws -> [CodexLBEncryptedAccount] {
        let fileManager = FileManager.default
        let tempDirectory = fileManager.temporaryDirectory.appendingPathComponent(
            "opencode-bar-codex-lb-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: tempDirectory) }

        let tempDBURL = tempDirectory.appendingPathComponent("store.db")
        try fileManager.copyItem(at: databaseURL, to: tempDBURL)

        let optionalSidecars = [
            (
                source: URL(fileURLWithPath: databaseURL.path + "-wal"),
                destination: tempDirectory.appendingPathComponent("store.db-wal")
            ),
            (
                source: URL(fileURLWithPath: databaseURL.path + "-shm"),
                destination: tempDirectory.appendingPathComponent("store.db-shm")
            )
        ]
        for sidecar in optionalSidecars where fileManager.fileExists(atPath: sidecar.source.path) {
            try? fileManager.copyItem(at: sidecar.source, to: sidecar.destination)
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(tempDBURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw CodexLBError.sqliteOpenFailed
        }
        defer { sqlite3_close(db) }

        let queries = [
            """
            SELECT
                id,
                chatgpt_account_id,
                email,
                plan_type,
                status,
                access_token_encrypted,
                refresh_token_encrypted,
                id_token_encrypted,
                last_refresh
            FROM accounts
            """,
            """
            SELECT
                id,
                chatgpt_account_id,
                email,
                NULL AS plan_type,
                NULL AS status,
                access_token_encrypted,
                NULL AS refresh_token_encrypted,
                NULL AS id_token_encrypted,
                NULL AS last_refresh
            FROM accounts
            """,
            """
            SELECT
                id,
                NULL AS chatgpt_account_id,
                email,
                plan_type,
                status,
                access_token_encrypted,
                refresh_token_encrypted,
                id_token_encrypted,
                last_refresh
            FROM accounts
            """,
            """
            SELECT
                id,
                NULL AS chatgpt_account_id,
                email,
                NULL AS plan_type,
                NULL AS status,
                access_token_encrypted,
                NULL AS refresh_token_encrypted,
                NULL AS id_token_encrypted,
                NULL AS last_refresh
            FROM accounts
            """
        ]

        var statement: OpaquePointer?
        var prepared = false
        var prepareError = "Unknown SQLite error"
        for query in queries {
            if sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK {
                prepared = true
                break
            }
            if let errorMessage = sqlite3_errmsg(db) {
                prepareError = String(cString: errorMessage)
            }
        }
        guard prepared, let statement else {
            throw CodexLBError.sqlitePrepareFailed(prepareError)
        }
        defer { sqlite3_finalize(statement) }

        var accounts: [CodexLBEncryptedAccount] = []
        while true {
            let stepStatus = sqlite3_step(statement)
            if stepStatus == SQLITE_DONE {
                break
            }
            if stepStatus != SQLITE_ROW {
                throw CodexLBError.sqliteStepFailed(stepStatus)
            }

            guard let accessTokenEncrypted = sqliteColumnData(statement, index: 5), !accessTokenEncrypted.isEmpty else {
                continue
            }

            let account = CodexLBEncryptedAccount(
                accountId: sqliteColumnString(statement, index: 0),
                chatGPTAccountId: sqliteColumnString(statement, index: 1),
                email: sqliteColumnString(statement, index: 2),
                planType: sqliteColumnString(statement, index: 3),
                status: sqliteColumnString(statement, index: 4),
                accessTokenEncrypted: accessTokenEncrypted,
                refreshTokenEncrypted: sqliteColumnData(statement, index: 6),
                idTokenEncrypted: sqliteColumnData(statement, index: 7),
                lastRefresh: sqliteColumnString(statement, index: 8)
            )
            accounts.append(account)
        }

        return accounts
    }

    private func decodeBase64URL(_ rawValue: String) throws -> Data {
        var sanitized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        sanitized = sanitized
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")

        let remainder = sanitized.count % 4
        if remainder != 0 {
            sanitized += String(repeating: "=", count: 4 - remainder)
        }

        guard let decoded = Data(base64Encoded: sanitized) else {
            throw CodexLBError.invalidFernetToken
        }
        return decoded
    }

    private func decodeCodexLBFernetKey(_ keyData: Data) throws -> Data {
        let keyString = String(data: keyData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
        guard !keyString.isEmpty else {
            throw CodexLBError.invalidFernetKey
        }
        let decodedKey = try decodeBase64URL(keyString)
        guard decodedKey.count == 32 else {
            throw CodexLBError.invalidFernetKey
        }
        return decodedKey
    }

    private func hmacSHA256(data: Data, key: Data) -> Data {
        var digest = Data(count: Int(CC_SHA256_DIGEST_LENGTH))
        digest.withUnsafeMutableBytes { digestBytes in
            data.withUnsafeBytes { dataBytes in
                key.withUnsafeBytes { keyBytes in
                    CCHmac(
                        CCHmacAlgorithm(kCCHmacAlgSHA256),
                        keyBytes.baseAddress,
                        key.count,
                        dataBytes.baseAddress,
                        data.count,
                        digestBytes.baseAddress
                    )
                }
            }
        }
        return digest
    }

    private func aesCBCDecrypt(ciphertext: Data, key: Data, iv: Data) throws -> Data {
        let outputLength = ciphertext.count + kCCBlockSizeAES128
        var output = Data(count: outputLength)
        var decryptedLength: size_t = 0

        let cryptStatus = output.withUnsafeMutableBytes { outputBytes in
            ciphertext.withUnsafeBytes { cipherBytes in
                iv.withUnsafeBytes { ivBytes in
                    key.withUnsafeBytes { keyBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            cipherBytes.baseAddress,
                            ciphertext.count,
                            outputBytes.baseAddress,
                            outputLength,
                            &decryptedLength
                        )
                    }
                }
            }
        }

        guard cryptStatus == kCCSuccess else {
            throw CodexLBError.aesDecryptFailed(cryptStatus)
        }

        return output.prefix(decryptedLength)
    }

    private func decryptCodexLBFernetToken(_ encryptedToken: Data, key: Data) throws -> String {
        let tokenData: Data
        if encryptedToken.first == 0x80 {
            tokenData = encryptedToken
        } else {
            guard let tokenString = String(data: encryptedToken, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !tokenString.isEmpty else {
                throw CodexLBError.invalidFernetToken
            }
            tokenData = try decodeBase64URL(tokenString)
        }

        guard tokenData.count > 57, tokenData.first == 0x80 else {
            throw CodexLBError.invalidFernetToken
        }

        let signatureStart = tokenData.count - 32
        let signedData = tokenData.prefix(signatureStart)
        let signature = tokenData.suffix(32)

        let signingKey = key.prefix(16)
        let encryptionKey = key.suffix(16)
        let expectedSignature = hmacSHA256(data: Data(signedData), key: Data(signingKey))
        guard expectedSignature == signature else {
            throw CodexLBError.invalidFernetSignature
        }

        // Fernet payload layout: version(1) + timestamp(8) + iv(16) + ciphertext + hmac(32)
        let ivStart = 1 + 8
        let ivEnd = ivStart + 16
        guard signatureStart > ivEnd else {
            throw CodexLBError.invalidFernetToken
        }
        let iv = tokenData.subdata(in: ivStart..<ivEnd)
        let ciphertext = tokenData.subdata(in: ivEnd..<signatureStart)

        let decrypted = try aesCBCDecrypt(ciphertext: ciphertext, key: Data(encryptionKey), iv: iv)
        guard let token = String(data: decrypted, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !token.isEmpty else {
            throw CodexLBError.invalidDecryptedToken
        }

        return token
    }

    func makeCodexLBOpenAIAccount(
        from encryptedAccount: CodexLBEncryptedAccount,
        accessToken: String,
        authSourcePath: String
    ) -> OpenAIAuthAccount {
        let normalizedAccountId = encryptedAccount.accountId?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedChatGPTAccountId = encryptedAccount.chatGPTAccountId?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedEmail = encryptedAccount.email?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return OpenAIAuthAccount(
            accessToken: accessToken,
            accountId: normalizedAccountId?.isEmpty == true ? nil : normalizedAccountId,
            externalUsageAccountId: normalizedChatGPTAccountId?.isEmpty == true ? nil : normalizedChatGPTAccountId,
            email: normalizedEmail?.isEmpty == true ? nil : normalizedEmail,
            authSource: authSourcePath,
            sourceLabels: [openAISourceLabel(for: .codexLB)],
            source: .codexLB,
            credentialType: .oauthBearer
        )
    }

    func shouldIncludeCodexLBAccount(_ account: CodexLBEncryptedAccount) -> Bool {
        guard let status = normalizedNonEmpty(account.status)?.lowercased() else {
            return true
        }
        return status == "active"
    }

    func readCodexLBOpenAIAccounts() -> [OpenAIAuthAccount] {
        return queue.sync {
            if let cached = cachedCodexLBAccounts,
               let timestamp = codexLBCacheTimestamp,
               Date().timeIntervalSince(timestamp) < cacheValiditySeconds {
                return cached
            }

            let fileManager = FileManager.default
            for candidate in codexLBStorageCandidates() {
                guard fileManager.fileExists(atPath: candidate.databaseURL.path),
                      fileManager.fileExists(atPath: candidate.keyURL.path) else {
                    continue
                }
                guard fileManager.isReadableFile(atPath: candidate.databaseURL.path),
                      fileManager.isReadableFile(atPath: candidate.keyURL.path) else {
                    logger.warning("codex-lb files are not readable (db: \(candidate.databaseURL.path), key: \(candidate.keyURL.path))")
                    continue
                }

                do {
                    let keyData = try Data(contentsOf: candidate.keyURL)
                    let fernetKey = try decodeCodexLBFernetKey(keyData)
                    let encryptedAccounts = try queryCodexLBEncryptedAccounts(databaseURL: candidate.databaseURL)

                    if encryptedAccounts.isEmpty {
                        logger.info("codex-lb account table is empty at \(candidate.databaseURL.path)")
                        continue
                    }

                    var decodedAccounts: [OpenAIAuthAccount] = []
                    for encryptedAccount in encryptedAccounts {
                        guard shouldIncludeCodexLBAccount(encryptedAccount) else {
                            logger.info(
                                "Skipping inactive codex-lb OpenAI account with status \(encryptedAccount.status ?? "unknown", privacy: .public)"
                            )
                            continue
                        }

                        do {
                            let accessToken = try decryptCodexLBFernetToken(
                                encryptedAccount.accessTokenEncrypted,
                                key: fernetKey
                            )
                            decodedAccounts.append(
                                makeCodexLBOpenAIAccount(
                                    from: encryptedAccount,
                                    accessToken: accessToken,
                                    authSourcePath: candidate.databaseURL.path
                                )
                            )
                            // PII fields (email, account ID) kept at debug level to avoid
                            // leaking personal info in production console logs.
                            logger.debug(
                                """
                                \(candidate.databaseURL.path, privacy: .public) codex-lb account loaded: \
                                id=\(encryptedAccount.accountId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "nil"), \
                                chatgpt_account_id=\(encryptedAccount.chatGPTAccountId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "nil"), \
                                email=\(encryptedAccount.email ?? "unknown"), \
                                plan=\(encryptedAccount.planType ?? "unknown"), \
                                status=\(encryptedAccount.status ?? "unknown"), \
                                lastRefresh=\(encryptedAccount.lastRefresh ?? "unknown"), \
                                hasRefreshToken=\(encryptedAccount.refreshTokenEncrypted != nil ? "YES" : "NO"), \
                                hasIdToken=\(encryptedAccount.idTokenEncrypted != nil ? "YES" : "NO")
                                """
                            )
                        } catch {
                            logger.warning(
                                "Failed to decrypt codex-lb access token for account \(encryptedAccount.accountId ?? "unknown"): \(error.localizedDescription)"
                            )
                        }
                    }

                    let deduped = dedupeOpenAIAccounts(decodedAccounts)
                    if !deduped.isEmpty {
                        cachedCodexLBAccounts = deduped
                        codexLBCacheTimestamp = Date()
                        lastFoundCodexLBStorePath = candidate.databaseURL
                        lastFoundCodexLBKeyPath = candidate.keyURL
                        logger.info("Successfully loaded \(deduped.count) codex-lb OpenAI account(s) from: \(candidate.databaseURL.path)")
                        return deduped
                    }

                    logger.warning("codex-lb account rows found but no decryptable access token at \(candidate.databaseURL.path)")
                } catch {
                    logger.warning("Failed to read codex-lb accounts at \(candidate.databaseURL.path): \(error.localizedDescription)")
                }
            }

            cachedCodexLBAccounts = []
            codexLBCacheTimestamp = Date()
            lastFoundCodexLBStorePath = nil
            lastFoundCodexLBKeyPath = nil
            return []
        }
    }

    private func openAISourceLabel(for source: OpenAIAuthSource) -> String {
        switch source {
        case .opencodeAuth:
            return "OpenCode"
        case .openCodeMultiAuth:
            return "OpenCode Multi Auth"
        case .openCodeAnthropicAuthCodexCache:
            return "OpenCode Anthropic Auth"
        case .codexLB:
            return "Codex LB"
        case .codexAuth:
            return "Codex"
        }
    }

    private func claudeSourceLabel(for source: ClaudeAuthSource) -> String {
        switch source {
        case .opencodeAuth:
            return "OpenCode"
        case .claudeCodeConfig:
            return "Claude Code"
        case .claudeCodeKeychain:
            return "Claude Code (Keychain)"
        case .claudeLegacyCredentials:
            return "Claude Code (Legacy)"
        }
    }

    private func geminiSourceLabel(for source: GeminiAuthSource) -> String {
        switch source {
        case .opencodeAuth:
            return "OpenCode"
        case .antigravity:
            return "Antigravity"
        case .oauthCreds:
            return "Gemini CLI"
        }
    }

    private func mergeSourceLabels(_ primary: [String], _ fallback: [String]) -> [String] {
        var merged: [String] = []
        for label in primary + fallback {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !merged.contains(trimmed) else { continue }
            merged.append(trimmed)
        }
        return merged
    }

    private func normalizedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private struct ResolvedOpenAIAuthMetadata {
        let accountId: String?
        let overrideAccountId: String?
        let email: String?
        let tokenExpiry: Date?
    }

    private func resolvedOpenAIAuthMetadata(from oauth: OpenCodeAuth.OAuth?) -> ResolvedOpenAIAuthMetadata {
        let accessTokenPayload = decodeOpenAIAccessTokenPayload(oauth?.access)
        let idTokenPayload = decodeOpenAIIDTokenPayload(oauth?.idToken)
        let tokenAccountId = normalizedNonEmpty(accessTokenPayload?.auth?.chatGPTAccountId)
        let overrideAccountId = normalizedNonEmpty(oauth?.accountIdOverride)
            ?? normalizedNonEmpty(oauth?.organizationIdOverride)
            ?? normalizedNonEmpty(oauth?.accountId)
        let email = normalizedNonEmpty(idTokenPayload?.email)
            ?? normalizedNonEmpty(accessTokenPayload?.profile?.email)

        return ResolvedOpenAIAuthMetadata(
            accountId: tokenAccountId ?? overrideAccountId,
            overrideAccountId: overrideAccountId,
            email: email,
            tokenExpiry: accessTokenPayload?.exp.map { Date(timeIntervalSince1970: $0) }
        )
    }

    // Intentionally internal for unit coverage of source priority and cross-source account merging.
    func dedupeOpenAIAccounts(
        _ accounts: [OpenAIAuthAccount],
        endpointMode: CodexEndpointMode = .directChatGPT
    ) -> [OpenAIAuthAccount] {
        func priority(for source: OpenAIAuthSource) -> Int {
            switch source {
            case .opencodeAuth: return 3
            case .codexAuth: return 2
            case .openCodeMultiAuth: return 1
            case .openCodeAnthropicAuthCodexCache: return -1
            case .codexLB: return 0
            }
        }

        // A group is one real account. Its workspace ID is tracked explicitly so a merge that is
        // won by a source without a comparable ID cannot make the group look compatible with others.
        struct Group {
            var account: OpenAIAuthAccount
            var workspaceId: String?
            var order: Int
        }

        func combine(_ lhs: Group, _ rhs: Group) -> Group {
            let (first, second) = lhs.order <= rhs.order ? (lhs, rhs) : (rhs, lhs)
            let (primary, fallback) = priority(for: second.account.source) > priority(for: first.account.source)
                ? (second, first) : (first, second)
            var merged = mergeOpenAIAccount(primary: primary.account, fallback: fallback.account, endpointMode: endpointMode)
            let workspaceId = first.workspaceId ?? second.workspaceId
            merged.workspaceId = workspaceId
            merged.hasResolvedWorkspace = true
            return Group(account: merged, workspaceId: workspaceId, order: first.order)
        }

        // Pass 1: same real workspace. Sources that only know a local ID fall back to that ID.
        var groups: [Group] = []
        var groupIndexByKey: [String: Int] = [:]
        for (order, account) in accounts.enumerated() {
            let workspaceId = openAIWorkspaceId(for: account)
            let dedupeKey: String
            if let workspaceId {
                dedupeKey = "id:\(workspaceId)"
            } else if let accountId = normalizedNonEmpty(account.accountId) {
                dedupeKey = "id:\(accountId)"
            } else if let email = normalizedNonEmpty(account.email)?.lowercased() {
                dedupeKey = "email:\(email)"
            } else {
                dedupeKey = "token:\(account.accessToken)"
            }

            let group = Group(account: account, workspaceId: workspaceId, order: order)
            if let index = groupIndexByKey[dedupeKey] {
                groups[index] = combine(groups[index], group)
            } else {
                groupIndexByKey[dedupeKey] = groups.count
                groups.append(group)
            }
        }

        // Pass 2: same email. Groups that name a workspace go first, so the result does not depend
        // on input order. A group without a comparable workspace joins only when exactly one
        // workspace shares its email; otherwise it stays separate instead of picking one.
        var results: [Group] = []
        var indicesByEmail: [String: [Int]] = [:]
        for group in groups.filter({ $0.workspaceId != nil }) + groups.filter({ $0.workspaceId == nil }) {
            guard let email = normalizedNonEmpty(group.account.email)?.lowercased() else {
                results.append(group)
                continue
            }

            let indices = indicesByEmail[email, default: []]
            let target: Int?
            if let workspaceId = group.workspaceId {
                target = indices.first { results[$0].workspaceId == workspaceId }
            } else if let unnamed = indices.first(where: { results[$0].workspaceId == nil }) {
                target = unnamed
            } else {
                target = indices.count == 1 ? indices[0] : nil
            }

            if let target {
                results[target] = combine(results[target], group)
            } else {
                indicesByEmail[email, default: []].append(results.count)
                results.append(group)
            }
        }

        return results.sorted { $0.order < $1.order }.map(\.account)
    }

    /// ChatGPT workspace ID that is comparable across auth sources, or nil when a source only
    /// knows a local ID. codex-lb rows use a database-local ID, and plugin stores may fall back
    /// to their own account IDs, so those sources only count when the ChatGPT ID is explicit.
    func openAIWorkspaceId(for account: OpenAIAuthAccount) -> String? {
        if account.hasResolvedWorkspace { return normalizedNonEmpty(account.workspaceId) }
        switch account.source {
        case .opencodeAuth, .codexAuth:
            return account.credentialType == .oauthBearer ? normalizedNonEmpty(account.accountId) : nil
        case .codexLB:
            return normalizedNonEmpty(account.externalUsageAccountId)
        case .openCodeMultiAuth, .openCodeAnthropicAuthCodexCache:
            return normalizedNonEmpty(decodeOpenAIAccessTokenPayload(account.accessToken)?.auth?.chatGPTAccountId)
        }
    }

    private func isOpenCodeAndCodexOAuth(_ first: OpenAIAuthAccount, _ second: OpenAIAuthAccount) -> Bool {
        first.credentialType == .oauthBearer && second.credentialType == .oauthBearer
            && Set([first.source, second.source]) == [.opencodeAuth, .codexAuth]
    }

    private func mergeOpenAIAccount(
        primary: OpenAIAuthAccount,
        fallback: OpenAIAuthAccount,
        endpointMode: CodexEndpointMode
    ) -> OpenAIAuthAccount {
        let primaryAccountId = primary.accountId?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackAccountId = fallback.accountId?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryEmail = primary.email?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackEmail = fallback.email?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let mergedSourceLabels = mergeSourceLabels(primary.sourceLabels, fallback.sourceLabels)
        if primary.source == .codexAuth, fallback.source != .codexAuth {
            logger.debug(
                "OpenAI account merge selected Codex native auth over \(self.openAISourceLabel(for: fallback.source), privacy: .public) for a matching account"
            )
        }

        // Token freshness fallback: if primary's token is expired but fallback has a fresher
        // valid token (e.g. anthropic-auth caches a new token that multi-auth missed), swap to
        // the fallback token + refresh chain. Without this, dedupe picks the high-priority
        // source even when its token is dead, and that account silently disappears after 401.
        let now = Date()
        let primaryExpired = primary.expiresAt.map { $0 <= now } ?? false
        let fallbackValid = (fallback.expiresAt.map { $0 > now } ?? false) && !fallback.accessToken.isEmpty
        // External usage services keep their existing credential selection.
        if endpointMode == .directChatGPT,
           isOpenCodeAndCodexOAuth(primary, fallback),
           let accountID = normalizedNonEmpty(primary.accountId),
           accountID == normalizedNonEmpty(fallback.accountId) {
            let useFallback = primaryExpired && !fallback.accessToken.isEmpty
                && (fallback.expiresAt.map { $0 > now } ?? true)
            let selected = useFallback ? fallback : primary
            let alternate = useFallback ? primary : fallback
            return OpenAIAuthAccount(
                accessToken: selected.accessToken,
                accountId: accountID,
                externalUsageAccountId: selected.externalUsageAccountId ?? alternate.externalUsageAccountId,
                email: selected.email ?? alternate.email,
                authSource: selected.authSource,
                sourceLabels: mergeSourceLabels(selected.sourceLabels, alternate.sourceLabels),
                source: selected.source,
                credentialType: selected.credentialType,
                refreshToken: selected.refreshToken ?? alternate.refreshToken,
                expiresAt: selected.expiresAt,
                idToken: selected.idToken,
                cachedCodexUsage: primary.cachedCodexUsage ?? fallback.cachedCodexUsage,
                alternateAccounts: alternate.accessToken == selected.accessToken ? [] : [alternate]
            )
        }
        let isNativeSource = primary.source == .opencodeAuth || primary.source == .codexAuth
        let useFallbackToken = !isNativeSource && primaryExpired && fallbackValid

        return OpenAIAuthAccount(
            accessToken: useFallbackToken ? fallback.accessToken : primary.accessToken,
            accountId: (primaryAccountId?.isEmpty == false) ? primaryAccountId : fallbackAccountId,
            externalUsageAccountId: normalizedNonEmpty(primary.externalUsageAccountId) ?? normalizedNonEmpty(fallback.externalUsageAccountId),
            email: (primaryEmail?.isEmpty == false) ? primaryEmail : fallbackEmail,
            authSource: primary.authSource,
            sourceLabels: mergedSourceLabels,
            source: primary.source,
            credentialType: primary.credentialType,
            refreshToken: useFallbackToken
                ? (normalizedNonEmpty(fallback.refreshToken) ?? normalizedNonEmpty(primary.refreshToken))
                : (normalizedNonEmpty(primary.refreshToken) ?? normalizedNonEmpty(fallback.refreshToken)),
            expiresAt: isNativeSource ? primary.expiresAt
                : (useFallbackToken ? fallback.expiresAt : (primary.expiresAt ?? fallback.expiresAt)),
            idToken: useFallbackToken
                ? (normalizedNonEmpty(fallback.idToken) ?? normalizedNonEmpty(primary.idToken))
                : (normalizedNonEmpty(primary.idToken) ?? normalizedNonEmpty(fallback.idToken)),
            cachedCodexUsage: primary.cachedCodexUsage ?? fallback.cachedCodexUsage,
            alternateAccounts: useFallbackToken ? [] : primary.alternateAccounts
        )
    }

    // MARK: - Shared JSON Helpers

    private func normalizedKey(_ key: String) -> String {
        return key.lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
    }

    private func readJSONDictionary(at url: URL) -> [String: Any]? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        guard fileManager.isReadableFile(atPath: url.path) else {
            logger.warning("JSON file not readable at \(url.path)")
            return nil
        }
        do {
            let data = try Data(contentsOf: url)
            let json = try JSONSerialization.jsonObject(with: data, options: [])
            return json as? [String: Any]
        } catch {
            logger.warning("Failed to parse JSON at \(url.path): \(error.localizedDescription)")
            return nil
        }
    }

    private func findStringValue(in object: Any?, matching keys: Set<String>) -> String? {
        if let dict = object as? [String: Any] {
            for (key, value) in dict {
                let normalized = normalizedKey(key)
                if keys.contains(normalized), let stringValue = value as? String, !stringValue.isEmpty {
                    return stringValue
                }
                if let nested = findStringValue(in: value, matching: keys) {
                    return nested
                }
            }
        } else if let array = object as? [Any] {
            for item in array {
                if let nested = findStringValue(in: item, matching: keys) {
                    return nested
                }
            }
        }
        return nil
    }

    private func findIntValue(in object: Any?, matching keys: Set<String>) -> Int? {
        if let dict = object as? [String: Any] {
            for (key, value) in dict {
                let normalized = normalizedKey(key)
                if keys.contains(normalized) {
                    if let intValue = value as? Int {
                        return intValue
                    }
                    if let numberValue = value as? NSNumber {
                        return numberValue.intValue
                    }
                    if let stringValue = value as? String, let intValue = Int(stringValue) {
                        return intValue
                    }
                }
                if let nested = findIntValue(in: value, matching: keys) {
                    return nested
                }
            }
        } else if let array = object as? [Any] {
            for item in array {
                if let nested = findIntValue(in: item, matching: keys) {
                    return nested
                }
            }
        }
        return nil
    }

    private func findInt64Value(in object: Any?, matching keys: Set<String>) -> Int64? {
        if let dict = object as? [String: Any] {
            for (key, value) in dict {
                let normalized = normalizedKey(key)
                if keys.contains(normalized) {
                    if let intValue = value as? Int64 {
                        return intValue
                    }
                    if let intValue = value as? Int {
                        return Int64(intValue)
                    }
                    if let numberValue = value as? NSNumber {
                        return numberValue.int64Value
                    }
                    if let stringValue = value as? String,
                       let intValue = Int64(stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        return intValue
                    }
                }
                if let nested = findInt64Value(in: value, matching: keys) {
                    return nested
                }
            }
        } else if let array = object as? [Any] {
            for item in array {
                if let nested = findInt64Value(in: item, matching: keys) {
                    return nested
                }
            }
        }
        return nil
    }

    private func findDirectStringValue(in dict: [String: Any], matching keys: Set<String>) -> String? {
        for (key, value) in dict {
            let normalized = normalizedKey(key)
            guard keys.contains(normalized),
                  let stringValue = value as? String else {
                continue
            }
            let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    private func findDirectInt64Value(in dict: [String: Any], matching keys: Set<String>) -> Int64? {
        for (key, value) in dict {
            let normalized = normalizedKey(key)
            guard keys.contains(normalized) else { continue }
            if let intValue = value as? Int64 {
                return intValue
            }
            if let intValue = value as? Int {
                return Int64(intValue)
            }
            if let numberValue = value as? NSNumber {
                return numberValue.int64Value
            }
            if let stringValue = value as? String,
               let intValue = Int64(stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return intValue
            }
        }
        return nil
    }

    private func dateFromEpoch(_ rawValue: Int64?) -> Date? {
        guard let rawValue else { return nil }
        let seconds: Double
        // Heuristic: values with 13+ digits are milliseconds.
        if rawValue > 9_999_999_999 {
            seconds = Double(rawValue) / 1000.0
        } else {
            seconds = Double(rawValue)
        }
        return Date(timeIntervalSince1970: seconds)
    }

    private func parseISO8601Date(_ value: String?) -> Date? {
        guard let value = normalizedNonEmpty(value) else { return nil }

        let formatterWithFrac = ISO8601DateFormatter()
        formatterWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatterWithFrac.date(from: value) {
            return date
        }

        let formatterWithoutFrac = ISO8601DateFormatter()
        formatterWithoutFrac.formatOptions = [.withInternetDateTime]
        return formatterWithoutFrac.date(from: value)
    }

    private struct ClaudeOAuthPayload {
        let accessToken: String
        let refreshToken: String?
        let expiresAt: Date?
        let accountId: String?
        let email: String?
    }

    private struct OpenAIMultiAuthPayload {
        let accessToken: String
        let accountId: String?
        let email: String?
        let refreshToken: String?
        let expiresAt: Date?
        let idToken: String?
    }

    private func valueForNormalizedKey(_ normalizedKeyName: String, in dict: [String: Any]) -> Any? {
        for (key, value) in dict where normalizedKey(key) == normalizedKeyName {
            return value
        }
        return nil
    }

    private func extractClaudeOAuthPayload(from dict: [String: Any]) -> ClaudeOAuthPayload? {
        let accessKeys: Set<String> = ["accesstoken", "access", "oauthtoken", "token"]
        let refreshKeys: Set<String> = ["refreshtoken", "oauthrefreshtoken", "refresh"]
        let expiresKeys: Set<String> = ["expiresat", "expires", "expiration", "expiresin"]
        let accountKeys: Set<String> = ["accountid", "userid", "id"]
        let emailKeys: Set<String> = ["email", "useremail", "login", "username"]

        var candidates: [(object: Any, allowRecursive: Bool)] = []
        if let claudeAiOAuth = valueForNormalizedKey("claudeaioauth", in: dict) {
            candidates.append((claudeAiOAuth, true))
        }
        if let claudeOAuth = valueForNormalizedKey("claudeoauth", in: dict) {
            candidates.append((claudeOAuth, true))
        }
        if let oauth = valueForNormalizedKey("oauth", in: dict) {
            candidates.append((oauth, true))
        }
        // Last resort: only direct key lookup on the top-level object to avoid
        // accidentally picking unrelated nested MCP tokens.
        candidates.append((dict, false))

        for candidate in candidates {
            let accessToken: String?
            let refreshToken: String?
            let expiresRaw: Int64?
            let accountIdString: String?
            let accountIdNumeric: Int64?
            let email: String?

            if let candidateDict = candidate.object as? [String: Any] {
                accessToken = findDirectStringValue(in: candidateDict, matching: accessKeys)
                    ?? (candidate.allowRecursive ? findStringValue(in: candidateDict, matching: accessKeys) : nil)
                refreshToken = findDirectStringValue(in: candidateDict, matching: refreshKeys)
                    ?? (candidate.allowRecursive ? findStringValue(in: candidateDict, matching: refreshKeys) : nil)
                expiresRaw = findDirectInt64Value(in: candidateDict, matching: expiresKeys)
                    ?? (candidate.allowRecursive ? findInt64Value(in: candidateDict, matching: expiresKeys) : nil)
                accountIdString = findDirectStringValue(in: candidateDict, matching: accountKeys)
                    ?? (candidate.allowRecursive ? findStringValue(in: candidateDict, matching: accountKeys) : nil)
                accountIdNumeric = findDirectInt64Value(in: candidateDict, matching: accountKeys)
                    ?? (candidate.allowRecursive ? findInt64Value(in: candidateDict, matching: accountKeys) : nil)
                email = findDirectStringValue(in: candidateDict, matching: emailKeys)
                    ?? (candidate.allowRecursive ? findStringValue(in: candidateDict, matching: emailKeys) : nil)
            } else {
                accessToken = candidate.allowRecursive ? findStringValue(in: candidate.object, matching: accessKeys) : nil
                refreshToken = candidate.allowRecursive ? findStringValue(in: candidate.object, matching: refreshKeys) : nil
                expiresRaw = candidate.allowRecursive ? findInt64Value(in: candidate.object, matching: expiresKeys) : nil
                accountIdString = candidate.allowRecursive ? findStringValue(in: candidate.object, matching: accountKeys) : nil
                accountIdNumeric = candidate.allowRecursive ? findInt64Value(in: candidate.object, matching: accountKeys) : nil
                email = candidate.allowRecursive ? findStringValue(in: candidate.object, matching: emailKeys) : nil
            }

            guard let accessToken = normalizedNonEmpty(accessToken) else { continue }
            let accountId = normalizedNonEmpty(accountIdString) ?? accountIdNumeric.map { String($0) }
            let normalizedRefreshToken = normalizedNonEmpty(refreshToken)
            let expiresAt = expiresRaw.flatMap { rawValue -> Date? in
                if rawValue < 1_000_000_000 {
                    return Date().addingTimeInterval(TimeInterval(max(0, rawValue - 60)))
                }
                return dateFromEpoch(rawValue)
            } ?? parseISO8601Date(
                (candidate.object as? [String: Any]).flatMap { findDirectStringValue(in: $0, matching: expiresKeys) }
            )

            return ClaudeOAuthPayload(
                accessToken: accessToken,
                refreshToken: normalizedRefreshToken,
                expiresAt: expiresAt,
                accountId: accountId,
                email: normalizedNonEmpty(email)
            )
        }

        return nil
    }

    private func openCodeMultiAuthPaths() -> [URL] {
        let fileManager = FileManager.default
        let openCodeRoot = homeDirectory.appendingPathComponent(".opencode", isDirectory: true)

        var paths: [URL] = [
            openCodeRoot.appendingPathComponent("auth").appendingPathComponent("openai.json"),
            openCodeRoot.appendingPathComponent("openai-codex-accounts.json")
        ]

        let projectsDir = openCodeRoot.appendingPathComponent("projects", isDirectory: true)
        if let projectDirectories = try? fileManager.contentsOfDirectory(
            at: projectsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            let projectFiles = projectDirectories
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                .map { $0.appendingPathComponent("openai-codex-accounts.json") }
            paths.append(contentsOf: projectFiles)
        }

        var deduped: [URL] = []
        var visited = Set<String>()
        for path in paths {
            let normalizedPath = path.standardizedFileURL.path
            if visited.insert(normalizedPath).inserted {
                deduped.append(path)
            }
        }
        return deduped
    }

    private func decodeOpenAIAccessTokenPayload(_ accessToken: String?) -> OpenAIAccessTokenPayload? {
        guard let token = normalizedNonEmpty(accessToken) else {
            return nil
        }

        let parts = token.split(separator: ".")
        guard parts.count >= 2 else {
            return nil
        }

        let payload = String(parts[1])
        do {
            let data = try decodeBase64URL(payload)
            return try JSONDecoder().decode(OpenAIAccessTokenPayload.self, from: data)
        } catch {
            logger.warning("Failed to decode OpenAI access token payload: \(error.localizedDescription)")
            return nil
        }
    }

    private func extractOpenAIMultiAuthPayload(from dict: [String: Any]) -> OpenAIMultiAuthPayload? {
        let accessKeys: Set<String> = ["accesstoken", "access", "oauthtoken", "token"]
        let refreshKeys: Set<String> = ["refreshtoken", "oauthrefreshtoken", "refresh"]
        let expiresKeys: Set<String> = ["expiresat", "expires", "expiration", "expiry"]
        let idTokenKeys: Set<String> = ["idtoken"]
        let accountKeys: Set<String> = ["accountid", "chatgptaccountid", "userid", "id"]
        let emailKeys: Set<String> = ["email", "useremail", "login", "username"]

        guard let accessToken = findDirectStringValue(in: dict, matching: accessKeys)
            ?? findStringValue(in: dict, matching: accessKeys) else {
            return nil
        }

        let accessTokenPayload = decodeOpenAIAccessTokenPayload(accessToken)
        let tokenAccountId = normalizedNonEmpty(accessTokenPayload?.auth?.chatGPTAccountId)
        let storedAccountId = findDirectStringValue(in: dict, matching: accountKeys)
            ?? findStringValue(in: dict, matching: accountKeys)
        let expiresRaw = findDirectInt64Value(in: dict, matching: expiresKeys)
            ?? findInt64Value(in: dict, matching: expiresKeys)
        let expiresAt = expiresRaw.flatMap { dateFromEpoch($0) } ?? parseISO8601Date(
            findDirectStringValue(in: dict, matching: expiresKeys)
                ?? findStringValue(in: dict, matching: expiresKeys)
        )
        let email = normalizedNonEmpty(accessTokenPayload?.profile?.email)
            ?? normalizedNonEmpty(findDirectStringValue(in: dict, matching: emailKeys)
            ?? findStringValue(in: dict, matching: emailKeys))

        return OpenAIMultiAuthPayload(
            accessToken: accessToken,
            accountId: tokenAccountId ?? normalizedNonEmpty(storedAccountId),
            email: email,
            refreshToken: normalizedNonEmpty(findDirectStringValue(in: dict, matching: refreshKeys)
                ?? findStringValue(in: dict, matching: refreshKeys)),
            expiresAt: expiresAt,
            idToken: normalizedNonEmpty(findDirectStringValue(in: dict, matching: idTokenKeys)
                ?? findStringValue(in: dict, matching: idTokenKeys))
        )
    }

    private func openCodeAnthropicCodexAccountPaths() -> [URL] {
        buildOpenCodeFilePaths(
            envVarName: "XDG_CONFIG_HOME",
            envRelativePathComponents: ["opencode", "opencode-anthropic-auth", "codex-accounts.json"],
            fallbackRelativePathComponents: [
                [".config", "opencode", "opencode-anthropic-auth", "codex-accounts.json"]
            ]
        )
    }

    private func boolValue(_ value: Any?) -> Bool? {
        if let bool = value as? Bool {
            return bool
        }
        if let number = value as? NSNumber {
            return number.boolValue
        }
        if let string = value as? String {
            switch string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "yes", "1":
                return true
            case "false", "no", "0":
                return false
            default:
                return nil
            }
        }
        return nil
    }

    private func directDoubleValue(in dict: [String: Any], matching keys: Set<String>) -> Double? {
        for (key, value) in dict where keys.contains(normalizedKey(key)) {
            if let double = value as? Double {
                return double
            }
            if let int = value as? Int {
                return Double(int)
            }
            if let number = value as? NSNumber {
                return number.doubleValue
            }
            if let string = value as? String {
                return Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return nil
    }

    private func directBoolValue(in dict: [String: Any], matching keys: Set<String>) -> Bool? {
        for (key, value) in dict where keys.contains(normalizedKey(key)) {
            if let bool = boolValue(value) {
                return bool
            }
        }
        return nil
    }

    private func parseOpenCodeAnthropicCodexUsageWindow(_ value: Any?) -> CodexCachedUsageWindow? {
        guard let dict = value as? [String: Any],
              let utilization = directDoubleValue(in: dict, matching: ["utilization", "usedpercent", "usagepercent"]) else {
            return nil
        }

        let resetDate = parseISO8601Date(findDirectStringValue(in: dict, matching: ["resetsat", "resetat"]))
            ?? dateFromEpoch(findDirectInt64Value(in: dict, matching: ["resetsat", "resetat"]))
        let label = normalizedNonEmpty(findDirectStringValue(in: dict, matching: ["label", "windowlabel"]))
        let windowMs = findDirectInt64Value(in: dict, matching: ["windowms"]).map { Int($0) }

        return CodexCachedUsageWindow(
            utilization: utilization,
            resetsAt: resetDate,
            label: label,
            windowMs: windowMs
        )
    }

    private func parseOpenCodeAnthropicCodexUsage(_ value: Any?) -> CodexCachedUsageSnapshot? {
        guard let dict = value as? [String: Any] else {
            return nil
        }

        let primary = parseOpenCodeAnthropicCodexUsageWindow(valueForNormalizedKey("primary", in: dict))
        let secondary = parseOpenCodeAnthropicCodexUsageWindow(valueForNormalizedKey("secondary", in: dict))
        let sparkPrimary = parseOpenCodeAnthropicCodexUsageWindow(valueForNormalizedKey("sparkprimary", in: dict))
        let sparkSecondary = parseOpenCodeAnthropicCodexUsageWindow(valueForNormalizedKey("sparksecondary", in: dict))

        guard primary != nil || secondary != nil || sparkPrimary != nil || sparkSecondary != nil else {
            return nil
        }

        return CodexCachedUsageSnapshot(
            fetchedAt: dateFromEpoch(findDirectInt64Value(in: dict, matching: ["fetchedat"])),
            planType: normalizedNonEmpty(findDirectStringValue(in: dict, matching: ["plantype"])),
            primary: primary,
            secondary: secondary,
            sparkPrimary: sparkPrimary,
            sparkSecondary: sparkSecondary,
            creditsBalance: directDoubleValue(in: dict, matching: ["creditsbalance", "balance"]),
            creditsUnlimited: directBoolValue(in: dict, matching: ["creditsunlimited", "unlimited"])
        )
    }

    private func shouldIncludeOpenCodeAnthropicCodexAccount(_ accountDict: [String: Any]) -> Bool {
        if let enabled = boolValue(valueForNormalizedKey("enabled", in: accountDict)), !enabled {
            return false
        }
        guard let status = normalizedNonEmpty(findDirectStringValue(in: accountDict, matching: ["status"]))?.lowercased() else {
            return true
        }
        return status == "active"
    }

    func readOpenCodeAnthropicCodexAccountFiles(at paths: [URL]) -> [OpenAIAuthAccount] {
        var accounts: [OpenAIAuthAccount] = []

        for path in paths {
            guard let dict = readJSONDictionary(at: path) else { continue }
            let rawAccounts = valueForNormalizedKey("accounts", in: dict) as? [Any] ?? [dict]
            var pathAccounts: [OpenAIAuthAccount] = []

            for rawAccount in rawAccounts {
                guard let accountDict = rawAccount as? [String: Any],
                      shouldIncludeOpenCodeAnthropicCodexAccount(accountDict),
                      let cachedUsage = parseOpenCodeAnthropicCodexUsage(valueForNormalizedKey("usage", in: accountDict)) else {
                    continue
                }

                // Prefer JWT chatgpt_account_id over file's accountId/id field, because plugin
                // stores its own internal id (e.g. "e13fb177-...") that does NOT match the
                // ChatGPT-Account-Id header OpenAI expects, breaking dedupe with other sources.
                let accessTokenStr = normalizedNonEmpty(findDirectStringValue(
                    in: accountDict,
                    matching: ["access", "accesstoken"]
                ))
                let jwtAccountId = normalizedNonEmpty(
                    decodeOpenAIAccessTokenPayload(accessTokenStr)?.auth?.chatGPTAccountId
                )
                let storedAccountId = normalizedNonEmpty(findDirectStringValue(
                    in: accountDict,
                    matching: ["accountid", "chatgptaccountid"]
                )) ?? normalizedNonEmpty(findDirectStringValue(in: accountDict, matching: ["id"]))
                let accountId = jwtAccountId ?? storedAccountId
                let email = normalizedNonEmpty(findDirectStringValue(
                    in: accountDict,
                    matching: ["email", "useremail", "login", "username"]
                ))
                guard accountId != nil || email != nil else {
                    continue
                }

                let refreshToken = normalizedNonEmpty(findDirectStringValue(
                    in: accountDict,
                    matching: ["refresh", "refreshtoken"]
                ))
                let idToken = normalizedNonEmpty(findDirectStringValue(
                    in: accountDict,
                    matching: ["idtoken"]
                ))
                let expiresAt = dateFromEpoch(findDirectInt64Value(
                    in: accountDict,
                    matching: ["expires", "expiresat"]
                ))

                pathAccounts.append(
                    OpenAIAuthAccount(
                        accessToken: accessTokenStr ?? "",
                        accountId: accountId,
                        externalUsageAccountId: nil,
                        email: email,
                        authSource: path.path,
                        sourceLabels: [openAISourceLabel(for: .openCodeAnthropicAuthCodexCache)],
                        source: .openCodeAnthropicAuthCodexCache,
                        credentialType: .oauthBearer,
                        refreshToken: refreshToken,
                        expiresAt: expiresAt,
                        idToken: idToken,
                        cachedCodexUsage: cachedUsage
                    )
                )
            }

            if !pathAccounts.isEmpty {
                logger.info("Loaded \(pathAccounts.count) cached Codex account(s) from opencode-anthropic-auth at \(path.path)")
                accounts.append(contentsOf: pathAccounts)
            }
        }

        return accounts
    }

    func readOpenAIMultiAuthFiles(at paths: [URL]) -> [OpenAIAuthAccount] {
        var accounts: [OpenAIAuthAccount] = []

        for path in paths {
            guard let dict = readJSONDictionary(at: path) else { continue }
            let rawAccounts = valueForNormalizedKey("accounts", in: dict) as? [Any] ?? [dict]
            var pathAccounts: [OpenAIAuthAccount] = []

            for rawAccount in rawAccounts {
                guard let accountDict = rawAccount as? [String: Any],
                      let payload = extractOpenAIMultiAuthPayload(from: accountDict) else {
                    continue
                }

                pathAccounts.append(
                    OpenAIAuthAccount(
                        accessToken: payload.accessToken,
                        accountId: payload.accountId,
                        externalUsageAccountId: nil,
                        email: payload.email,
                        authSource: path.path,
                        sourceLabels: [openAISourceLabel(for: .openCodeMultiAuth)],
                        source: .openCodeMultiAuth,
                        credentialType: .oauthBearer,
                        refreshToken: payload.refreshToken,
                        expiresAt: payload.expiresAt,
                        idToken: payload.idToken
                    )
                )
            }

            if !pathAccounts.isEmpty {
                logger.info("Loaded \(pathAccounts.count) OpenAI account(s) from oc-chatgpt-multi-auth at \(path.path)")
                accounts.append(contentsOf: pathAccounts)
            }
        }

        return accounts
    }

    private func readOpenAIMultiAuthFiles() -> [OpenAIAuthAccount] {
        return queue.sync {
            if let cached = cachedOpenCodeMultiAuthAccounts,
               let timestamp = openCodeMultiAuthAccountsCacheTimestamp,
               Date().timeIntervalSince(timestamp) < cacheValiditySeconds {
                return cached
            }

            let fileManager = FileManager.default
            let paths = openCodeMultiAuthPaths()
            let accounts = readOpenAIMultiAuthFiles(at: paths)
            let existingPaths = paths.filter { fileManager.fileExists(atPath: $0.path) }

            cachedOpenCodeMultiAuthAccounts = accounts
            openCodeMultiAuthAccountsCacheTimestamp = Date()
            lastFoundOpenCodeMultiAuthPaths = existingPaths
            return accounts
        }
    }

    private func readOpenCodeAnthropicCodexAccountFiles() -> [OpenAIAuthAccount] {
        return queue.sync {
            if let cached = cachedOpenCodeAnthropicCodexAccounts,
               let timestamp = openCodeAnthropicCodexAccountsCacheTimestamp,
               Date().timeIntervalSince(timestamp) < cacheValiditySeconds {
                return cached
            }

            let fileManager = FileManager.default
            let paths = openCodeAnthropicCodexAccountPaths()
            let accounts = readOpenCodeAnthropicCodexAccountFiles(at: paths)
            let existingPaths = paths.filter { fileManager.fileExists(atPath: $0.path) }

            cachedOpenCodeAnthropicCodexAccounts = accounts
            openCodeAnthropicCodexAccountsCacheTimestamp = Date()
            lastFoundOpenCodeAnthropicCodexAccountPaths = existingPaths
            return accounts
        }
    }

    private struct OpenAITokenRefreshResponse: Decodable {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: Double
        let idToken: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
            case idToken = "id_token"
        }
    }

    private enum OpenAITokenRefreshError: LocalizedError {
        case unsupportedSource
        case missingRefreshToken
        case invalidTokenURL
        case invalidResponse
        case httpStatus(Int)
        case missingAccessToken
        case storageUpdateFailed

        var errorDescription: String? {
            switch self {
            case .unsupportedSource:
                return "OpenAI token refresh is only supported for OpenCode Multi Auth accounts"
            case .missingRefreshToken:
                return "OpenAI refresh token is missing"
            case .invalidTokenURL:
                return "OpenAI token refresh URL is invalid"
            case .invalidResponse:
                return "OpenAI token refresh returned an invalid response"
            case .httpStatus(let status):
                return "OpenAI token refresh failed with HTTP \(status)"
            case .missingAccessToken:
                return "OpenAI token refresh response did not include an access token"
            case .storageUpdateFailed:
                return "OpenAI multi-auth account storage could not be updated"
            }
        }
    }

    func canRefreshOpenAIMultiAuthAccount(_ account: OpenAIAuthAccount) -> Bool {
        account.source == .openCodeMultiAuth
            && normalizedNonEmpty(account.refreshToken) != nil
            && account.credentialType == .oauthBearer
    }

    func openAIMultiAuthAccountNeedsRefresh(_ account: OpenAIAuthAccount, skew: TimeInterval = 60) -> Bool {
        guard canRefreshOpenAIMultiAuthAccount(account),
              let expiresAt = account.expiresAt else {
            return false
        }

        return expiresAt <= Date().addingTimeInterval(max(0, skew))
    }

    private func formURLEncodedBody(_ queryItems: [URLQueryItem]) -> Data {
        var components = URLComponents()
        components.queryItems = queryItems
        return components.percentEncodedQuery?.data(using: .utf8) ?? Data()
    }

    func refreshOpenAIMultiAuthAccount(_ account: OpenAIAuthAccount) async throws -> OpenAIAuthAccount {
        guard account.source == .openCodeMultiAuth else {
            throw OpenAITokenRefreshError.unsupportedSource
        }
        guard let refreshToken = normalizedNonEmpty(account.refreshToken) else {
            throw OpenAITokenRefreshError.missingRefreshToken
        }
        guard let tokenURL = URL(string: "https://auth.openai.com/oauth/token") else {
            throw OpenAITokenRefreshError.invalidTokenURL
        }

        logger.info("Refreshing OpenAI multi-auth token for Codex usage")

        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formURLEncodedBody([
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "client_id", value: "app_EMoamEEZ73f0CkXaXp7hrann")
        ])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw OpenAITokenRefreshError.invalidResponse
        }
        guard httpResponse.statusCode == 200 else {
            logger.warning("OpenAI multi-auth token refresh failed with status \(httpResponse.statusCode)")
            throw OpenAITokenRefreshError.httpStatus(httpResponse.statusCode)
        }

        let refreshResponse = try JSONDecoder().decode(OpenAITokenRefreshResponse.self, from: data)
        let accessToken = refreshResponse.accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accessToken.isEmpty else {
            throw OpenAITokenRefreshError.missingAccessToken
        }

        let refreshedAccessPayload = decodeOpenAIAccessTokenPayload(accessToken)
        let refreshedIDPayload = decodeOpenAIIDTokenPayload(refreshResponse.idToken)
        let refreshedAccount = OpenAIAuthAccount(
            accessToken: accessToken,
            accountId: normalizedNonEmpty(refreshedAccessPayload?.auth?.chatGPTAccountId) ?? account.accountId,
            externalUsageAccountId: account.externalUsageAccountId,
            email: normalizedNonEmpty(refreshedIDPayload?.email)
                ?? normalizedNonEmpty(refreshedAccessPayload?.profile?.email)
                ?? account.email,
            authSource: account.authSource,
            sourceLabels: account.sourceLabels,
            source: account.source,
            credentialType: account.credentialType,
            refreshToken: normalizedNonEmpty(refreshResponse.refreshToken) ?? refreshToken,
            expiresAt: Date().addingTimeInterval(refreshResponse.expiresIn),
            idToken: normalizedNonEmpty(refreshResponse.idToken) ?? account.idToken
        )

        try persistOpenAIMultiAuthRefresh(original: account, refreshed: refreshedAccount)
        logger.info("OpenAI multi-auth token refresh succeeded for Codex usage")
        return refreshedAccount
    }

    private func persistOpenAIMultiAuthRefresh(original: OpenAIAuthAccount, refreshed: OpenAIAuthAccount) throws {
        let storageURL = URL(fileURLWithPath: original.authSource)
        try queue.sync {
            let fileManager = FileManager.default
            guard fileManager.fileExists(atPath: storageURL.path),
                  fileManager.isReadableFile(atPath: storageURL.path) else {
                throw OpenAITokenRefreshError.storageUpdateFailed
            }

            let data = try Data(contentsOf: storageURL)
            guard var root = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
                throw OpenAITokenRefreshError.storageUpdateFailed
            }

            var updated = false
            if var accounts = root["accounts"] as? [[String: Any]] {
                for index in accounts.indices where openAIMultiAuthStorageAccount(accounts[index], matches: original) {
                    updateOpenAIMultiAuthStorageAccount(&accounts[index], with: refreshed)
                    updated = true
                }
                root["accounts"] = accounts
            } else if openAIMultiAuthStorageAccount(root, matches: original) {
                updateOpenAIMultiAuthStorageAccount(&root, with: refreshed)
                updated = true
            }

            guard updated else {
                throw OpenAITokenRefreshError.storageUpdateFailed
            }

            let output = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            try output.write(to: storageURL, options: .atomic)

            cachedOpenCodeMultiAuthAccounts = nil
            openCodeMultiAuthAccountsCacheTimestamp = nil
        }
    }

    private func openAIMultiAuthStorageAccount(_ accountDict: [String: Any], matches account: OpenAIAuthAccount) -> Bool {
        let accessKeys: Set<String> = ["accesstoken", "access", "oauthtoken", "token"]
        let refreshKeys: Set<String> = ["refreshtoken", "oauthrefreshtoken", "refresh"]
        let accountKeys: Set<String> = ["accountid", "chatgptaccountid", "userid", "id"]
        let emailKeys: Set<String> = ["email", "useremail", "login", "username"]

        if let refreshToken = normalizedNonEmpty(account.refreshToken),
           normalizedNonEmpty(findDirectStringValue(in: accountDict, matching: refreshKeys)) == refreshToken {
            return true
        }

        if normalizedNonEmpty(findDirectStringValue(in: accountDict, matching: accessKeys)) == account.accessToken {
            return true
        }

        let storedAccountId = normalizedNonEmpty(findDirectStringValue(in: accountDict, matching: accountKeys))
        let storedEmail = normalizedNonEmpty(findDirectStringValue(in: accountDict, matching: emailKeys))?.lowercased()
        let accountIdMatches = storedAccountId != nil && storedAccountId == normalizedNonEmpty(account.accountId)
        let emailMatches = storedEmail != nil && storedEmail == normalizedNonEmpty(account.email)?.lowercased()
        return accountIdMatches && emailMatches
    }

    private func updateOpenAIMultiAuthStorageAccount(_ accountDict: inout [String: Any], with account: OpenAIAuthAccount) {
        accountDict["accessToken"] = account.accessToken
        accountDict["refreshToken"] = account.refreshToken
        accountDict["expiresAt"] = account.expiresAt.map { Int64($0.timeIntervalSince1970 * 1000) }
        if let idToken = normalizedNonEmpty(account.idToken) {
            accountDict["idToken"] = idToken
        }
    }

    private func parseJSONDictionary(from data: Data) -> [String: Any]? {
        guard let json = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = json as? [String: Any] else {
            return nil
        }
        return dict
    }

    private func parseJSONDictionary(from string: String) -> [String: Any]? {
        guard let data = string.data(using: .utf8) else {
            return nil
        }
        return parseJSONDictionary(from: data)
    }

    private func parseJSONStringCandidates(_ value: String) -> [String: Any]? {
        let trimmed = sanitizeJSONString(value).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        var candidates: [String] = [trimmed]
        if let fragmentStartIndex = trimmed.firstIndex(where: { char in
            char == "{" || char == "\"" || char == "["
        }) {
            let fragment = String(trimmed[fragmentStartIndex...])
            candidates.append(fragment)
        }

        for candidate in candidates {
            if let dict = parseJSONDictionary(from: candidate) {
                return dict
            }

            if !candidate.hasPrefix("{"),
               !candidate.hasSuffix("}"),
               candidate.contains(":"),
               let dict = parseJSONDictionary(from: "{\(candidate)}") {
                logger.info("Decoded wrapped keychain JSON payload")
                return dict
            }
        }

        return nil
    }

    private func extractQuotedValue(in payload: String, keys: [String]) -> String? {
        guard !keys.isEmpty else {
            return nil
        }

        let escapedKeys = keys.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let pattern = "\"(?:\(escapedKeys))\"\\s*:\\s*\"([^\"]+)\""
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(payload.startIndex..<payload.endIndex, in: payload)
        guard let match = regex.firstMatch(in: payload, options: [], range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: payload) else {
            return nil
        }
        let value = payload[captureRange].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func extractNumericValue(in payload: String, keys: [String]) -> String? {
        guard !keys.isEmpty else {
            return nil
        }

        let escapedKeys = keys.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let pattern = "\"(?:\(escapedKeys))\"\\s*:\\s*([0-9]+)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(payload.startIndex..<payload.endIndex, in: payload)
        guard let match = regex.firstMatch(in: payload, options: [], range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: payload) else {
            return nil
        }
        let value = payload[captureRange].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func extractKeychainFieldsFromLoosePayload(_ payload: String) -> [String: Any]? {
        let sanitized = sanitizeJSONString(payload).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitized.isEmpty else {
            return nil
        }

        let tokenKeys = [
            "accessToken", "access_token",
            "oauthToken", "oauth_token",
            "token"
        ]
        let emailKeys = [
            "email", "userEmail", "user_email",
            "login", "username"
        ]
        let accountKeys = ["accountId", "account_id", "userId", "user_id", "id"]
        let refreshKeys = ["refreshToken", "refresh_token", "oauthRefreshToken", "oauth_refresh_token", "refresh"]
        let expiresKeys = ["expiresAt", "expires_at", "expires", "expiration", "expiry"]

        var recovered: [String: Any] = [:]
        if let token = extractQuotedValue(in: sanitized, keys: tokenKeys) {
            recovered["accessToken"] = token
        }
        if let email = extractQuotedValue(in: sanitized, keys: emailKeys) {
            recovered["email"] = email
        }

        let accountId = extractQuotedValue(in: sanitized, keys: accountKeys)
            ?? extractNumericValue(in: sanitized, keys: accountKeys)
        if let accountId {
            recovered["accountId"] = accountId
        }

        if let refreshToken = extractQuotedValue(in: sanitized, keys: refreshKeys) {
            recovered["refreshToken"] = refreshToken
        }

        if let expiresAt = extractNumericValue(in: sanitized, keys: expiresKeys) {
            recovered["expiresAt"] = expiresAt
        }

        if recovered["accessToken"] == nil {
            let plainToken = sanitized.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if plainToken.hasPrefix("sk-ant-") || plainToken.hasPrefix("sk-") {
                recovered["accessToken"] = plainToken
            }
        }

        return recovered.isEmpty ? nil : recovered
    }

    private func sanitizeJSONString(_ value: String) -> String {
        let scalars = value.unicodeScalars.filter { scalar in
            if scalar.value == 9 || scalar.value == 10 || scalar.value == 13 {
                return true
            }
            return scalar.value >= 32
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private func decodeHexString(_ value: String) -> Data? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        let compact = trimmed.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\t", with: "")
        var hexPayload = compact

        let isStrictHex = hexPayload.allSatisfy { $0.isHexDigit }
        if !isStrictHex {
            let filtered = String(hexPayload.filter { $0.isHexDigit })
            let minStrictMatch = Int(Double(hexPayload.count) * 0.9)
            guard filtered.count >= minStrictMatch else {
                return nil
            }
            hexPayload = filtered
        }

        guard hexPayload.count.isMultiple(of: 2) else {
            return nil
        }

        var bytes = Data(capacity: hexPayload.count / 2)
        var index = hexPayload.startIndex
        while index < hexPayload.endIndex {
            let nextIndex = hexPayload.index(index, offsetBy: 2)
            let byteString = hexPayload[index..<nextIndex]
            guard let byte = UInt8(byteString, radix: 16) else {
                return nil
            }
            bytes.append(byte)
            index = nextIndex
        }
        return bytes
    }

    // Uses /usr/bin/security instead of SecItemCopyMatching to avoid keychain
    // password prompts. The security binary matches `apple-tool:` partition_id.
    private func readKeychainPasswordData(service: String, account: String? = nil) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        var args = ["find-generic-password", "-s", service]
        if let account = account {
            args += ["-a", account]
        }
        args.append("-w")
        process.arguments = args

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }

        guard process.terminationStatus == 0 else {
            return nil
        }

        let rawData = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let rawString = String(data: rawData, encoding: .utf8) else {
            // /usr/bin/security outputs text; non-UTF-8 data is unusable for
            // token/JSON consumers, so return nil instead of raw bytes.
            logger.debug("[Keychain] Output was not valid UTF-8 for service '\(service)'")
            return nil
        }
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.data(using: .utf8)
    }

    private func readKeychainJSON(service: String) -> [String: Any]? {
        guard let data = readKeychainPasswordData(service: service) else {
            return nil
        }

        if let dict = parseJSONDictionary(from: data) {
            return dict
        }

        if let rawString = String(data: data, encoding: .utf8) {
            let sanitized = sanitizeJSONString(rawString).trimmingCharacters(in: .whitespacesAndNewlines)

            if let dict = parseJSONStringCandidates(sanitized) {
                logger.info("Decoded sanitized keychain JSON payload for service \(service)")
                return dict
            }

            if let decodedHexData = decodeHexString(sanitized),
               !decodedHexData.isEmpty {
                if let dict = parseJSONDictionary(from: decodedHexData) {
                    logger.info("Decoded hex-encoded keychain JSON payload for service \(service)")
                    return dict
                }

                if let decodedHexString = String(data: decodedHexData, encoding: .utf8) {
                    if let dict = parseJSONStringCandidates(decodedHexString) {
                        logger.info("Decoded hex-encoded keychain JSON string payload for service \(service)")
                        return dict
                    }

                    if let recovered = extractKeychainFieldsFromLoosePayload(decodedHexString) {
                        logger.info("Recovered keychain auth fields from hex-encoded loose payload for service \(service)")
                        return recovered
                    }
                }
            }

            if let recovered = extractKeychainFieldsFromLoosePayload(sanitized) {
                logger.info("Recovered keychain auth fields from loose payload for service \(service)")
                return recovered
            }
        }

        logger.warning("Keychain payload for service \(service) is not valid JSON")
        return nil
    }

    // MARK: - Antigravity Accounts File Reading

    private func antigravityAccountsPath() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config")
            .appendingPathComponent("opencode")
            .appendingPathComponent("antigravity-accounts.json")
    }

    /// Thread-safe read of Antigravity accounts with caching
    func readAntigravityAccounts() -> AntigravityAccounts? {
        return queue.sync {
            if let cached = cachedAntigravityAccounts,
               let timestamp = antigravityCacheTimestamp,
               Date().timeIntervalSince(timestamp) < cacheValiditySeconds {
                return cached
            }
            
            let fileManager = FileManager.default
            let accountsPath = antigravityAccountsPath()
            
            guard fileManager.fileExists(atPath: accountsPath.path) else {
                return nil
            }
            guard fileManager.isReadableFile(atPath: accountsPath.path) else {
                logger.warning("Antigravity accounts file not readable at \(accountsPath.path)")
                return nil
            }
            
            do {
                let data = try Data(contentsOf: accountsPath)
                let accounts = try JSONDecoder().decode(AntigravityAccounts.self, from: data)
                cachedAntigravityAccounts = accounts
                antigravityCacheTimestamp = Date()
                logger.info("Successfully loaded Antigravity accounts")
                return accounts
            } catch let decodingError as DecodingError {
                logger.error("Failed to decode Antigravity accounts: \(String(describing: decodingError))")
                return nil
            } catch {
                logger.error("Failed to read Antigravity accounts: \(error.localizedDescription)")
                return nil
            }
        }
    }

    // MARK: - Claude Code Auth Discovery

    private func claudeCodeAuthPaths() -> [URL] {
        let homeDir = FileManager.default.homeDirectoryForCurrentUser
        return [
            homeDir
                .appendingPathComponent(".config")
                .appendingPathComponent("claude-code")
                .appendingPathComponent("auth.json")
        ]
    }

    /// Possible opencode-anthropic-auth accounts.json locations in priority order:
    /// 1. $XDG_CONFIG_HOME/opencode/opencode-anthropic-auth/accounts.json (if XDG_CONFIG_HOME is set)
    /// 2. ~/.config/opencode/opencode-anthropic-auth/accounts.json (plugin default)
    private func claudeAnthropicAuthPaths() -> [URL] {
        buildOpenCodeFilePaths(
            envVarName: "XDG_CONFIG_HOME",
            envRelativePathComponents: ["opencode", "opencode-anthropic-auth", "accounts.json"],
            fallbackRelativePathComponents: [
                [".config", "opencode", "opencode-anthropic-auth", "accounts.json"]
            ]
        )
    }

    func readClaudeAnthropicAuthFiles(at paths: [URL]) -> [ClaudeAuthAccount] {
        var accounts: [ClaudeAuthAccount] = []

        for path in paths {
            guard let dict = readJSONDictionary(at: path) else { continue }
            let rawAccounts = valueForNormalizedKey("accounts", in: dict) as? [Any] ?? [dict]
            var pathAccounts: [ClaudeAuthAccount] = []

            for rawAccount in rawAccounts {
                guard let accountDict = rawAccount as? [String: Any] else { continue }
                if let enabled = valueForNormalizedKey("enabled", in: accountDict) as? Bool,
                   enabled == false {
                    logger.info("Including disabled Claude account from opencode-anthropic-auth")
                }
                guard let payload = extractClaudeOAuthPayload(from: accountDict) else { continue }

                pathAccounts.append(
                    ClaudeAuthAccount(
                        accessToken: payload.accessToken,
                        accountId: payload.accountId,
                        email: payload.email,
                        refreshToken: payload.refreshToken,
                        expiresAt: payload.expiresAt,
                        authSource: path.path,
                        sourceLabels: [claudeSourceLabel(for: .opencodeAuth)],
                        source: .opencodeAuth
                    )
                )
            }

            if !pathAccounts.isEmpty {
                logger.info("Loaded \(pathAccounts.count) Claude account(s) from opencode-anthropic-auth at \(path.path)")
                accounts.append(contentsOf: pathAccounts)
            }
        }

        return accounts
    }

    private func readClaudeAnthropicAuthFiles() -> [ClaudeAuthAccount] {
        readClaudeAnthropicAuthFiles(at: claudeAnthropicAuthPaths())
    }

    private func readClaudeCodeAuthFiles() -> [ClaudeAuthAccount] {
        var accounts: [ClaudeAuthAccount] = []
        for path in claudeCodeAuthPaths() {
            guard let dict = readJSONDictionary(at: path) else { continue }
            guard let payload = extractClaudeOAuthPayload(from: dict) else { continue }

            accounts.append(
                ClaudeAuthAccount(
                    accessToken: payload.accessToken,
                    accountId: payload.accountId,
                    email: payload.email,
                    refreshToken: payload.refreshToken,
                    expiresAt: payload.expiresAt,
                    authSource: path.path,
                    sourceLabels: [claudeSourceLabel(for: .claudeCodeConfig)],
                    source: .claudeCodeConfig
                )
            )
        }
        return accounts
    }

    private func readClaudeCodeKeychainAccounts() -> [ClaudeAuthAccount] {
        let services = [
            "Claude Code-credentials",
            "Claude Code"
        ]

        var accounts: [ClaudeAuthAccount] = []
        for service in services {
            guard let dict = readKeychainJSON(service: service) else { continue }
            guard let payload = extractClaudeOAuthPayload(from: dict) else { continue }

            accounts.append(
                ClaudeAuthAccount(
                    accessToken: payload.accessToken,
                    accountId: payload.accountId,
                    email: payload.email,
                    refreshToken: payload.refreshToken,
                    expiresAt: payload.expiresAt,
                    authSource: "Keychain (\(service))",
                    sourceLabels: [claudeSourceLabel(for: .claudeCodeKeychain)],
                    source: .claudeCodeKeychain
                )
            )
        }
        return accounts
    }

    /// Gets all Claude accounts (OpenCode auth + Claude Code local auth)
    func getClaudeAccounts() -> [ClaudeAuthAccount] {
        if let cached = queue.sync(execute: {
            if let cached = cachedClaudeAccounts,
               let timestamp = claudeAccountsCacheTimestamp,
               Date().timeIntervalSince(timestamp) < cacheValiditySeconds {
                return cached
            }
            return nil
        }) {
            return cached
        }

        var accounts: [ClaudeAuthAccount] = []

        if let auth = readOpenCodeAuth(),
           let access = auth.anthropic?.access,
           !access.isEmpty {
            let authSource = openCodeAuthSourceLabel
            accounts.append(
                ClaudeAuthAccount(
                    accessToken: access,
                    accountId: auth.anthropic?.accountId,
                    email: nil,
                    refreshToken: normalizedNonEmpty(auth.anthropic?.refresh),
                    expiresAt: dateFromEpoch(auth.anthropic?.expires),
                    authSource: authSource,
                    sourceLabels: [claudeSourceLabel(for: .opencodeAuth)],
                    source: .opencodeAuth
                )
            )
        }

        accounts.append(contentsOf: readClaudeAnthropicAuthFiles())

        let keychainAccounts = readClaudeCodeKeychainAccounts()
        accounts.append(contentsOf: keychainAccounts)
        if keychainAccounts.isEmpty {
            logger.info("Claude keychain credentials unavailable; using Claude Code auth file fallback")
            accounts.append(contentsOf: readClaudeCodeAuthFiles())
        }

        let deduped = dedupeClaudeAccounts(accounts)
        logger.info("Claude accounts discovered: \(deduped.count)")
        queue.sync {
            cachedClaudeAccounts = deduped
            claudeAccountsCacheTimestamp = Date()
        }
        return deduped
    }

    private func dedupeClaudeAccounts(_ accounts: [ClaudeAuthAccount]) -> [ClaudeAuthAccount] {
        func priority(for source: ClaudeAuthSource) -> Int {
            switch source {
            case .opencodeAuth: return 3
            case .claudeCodeKeychain: return 2
            case .claudeCodeConfig: return 1
            case .claudeLegacyCredentials: return 0
            }
        }

        var byToken: [String: ClaudeAuthAccount] = [:]
        for account in accounts {
            if let existing = byToken[account.accessToken] {
                let accountPriority = priority(for: account.source)
                let existingPriority = priority(for: existing.source)
                if accountPriority > existingPriority {
                    byToken[account.accessToken] = mergeClaudeAccount(primary: account, fallback: existing)
                } else if existingPriority > accountPriority {
                    byToken[account.accessToken] = mergeClaudeAccount(primary: existing, fallback: account)
                } else {
                    byToken[account.accessToken] = mergeClaudeAccount(primary: existing, fallback: account)
                }
            } else {
                byToken[account.accessToken] = account
            }
        }
        return Array(byToken.values)
    }

    private func mergeClaudeAccount(primary: ClaudeAuthAccount, fallback: ClaudeAuthAccount) -> ClaudeAuthAccount {
        let primaryAccountId = primary.accountId?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackAccountId = fallback.accountId?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryEmail = primary.email?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackEmail = fallback.email?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let mergedSourceLabels = mergeSourceLabels(primary.sourceLabels, fallback.sourceLabels)
        let primaryRefreshToken = normalizedNonEmpty(primary.refreshToken)
        let fallbackRefreshToken = normalizedNonEmpty(fallback.refreshToken)
        let mergedRefreshToken = primaryRefreshToken ?? fallbackRefreshToken

        let mergedExpiresAt: Date?
        if let primaryExpires = primary.expiresAt,
           let fallbackExpires = fallback.expiresAt {
            mergedExpiresAt = max(primaryExpires, fallbackExpires)
        } else {
            mergedExpiresAt = primary.expiresAt ?? fallback.expiresAt
        }

        return ClaudeAuthAccount(
            accessToken: primary.accessToken,
            accountId: (primaryAccountId?.isEmpty == false) ? primaryAccountId : fallbackAccountId,
            email: (primaryEmail?.isEmpty == false) ? primaryEmail : fallbackEmail,
            refreshToken: mergedRefreshToken,
            expiresAt: mergedExpiresAt,
            authSource: primary.authSource,
            sourceLabels: mergedSourceLabels,
            source: primary.source
        )
    }

    // MARK: - GitHub Copilot Token Discovery

    private func copilotTokenPaths() -> [URL] {
        let fileManager = FileManager.default
        let homeDir = fileManager.homeDirectoryForCurrentUser
        var paths: [URL] = []

        if let xdgConfigHome = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !xdgConfigHome.isEmpty {
            let xdgBase = URL(fileURLWithPath: xdgConfigHome).appendingPathComponent("github-copilot")
            paths.append(xdgBase.appendingPathComponent("hosts.json"))
            paths.append(xdgBase.appendingPathComponent("apps.json"))
        }

        let linuxBase = homeDir
            .appendingPathComponent(".config")
            .appendingPathComponent("github-copilot")
        paths.append(linuxBase.appendingPathComponent("hosts.json"))
        paths.append(linuxBase.appendingPathComponent("apps.json"))

        let macBase = homeDir
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("github-copilot")
        paths.append(macBase.appendingPathComponent("hosts.json"))
        paths.append(macBase.appendingPathComponent("apps.json"))

        var uniquePaths: [URL] = []
        var seen = Set<String>()
        for path in paths {
            if seen.insert(path.path).inserted {
                uniquePaths.append(path)
            }
        }
        return uniquePaths
    }

    private func copilotAccountFromEntry(_ entry: [String: Any], source: CopilotAuthSource, authSource: String) -> CopilotAuthAccount? {
        let tokenKeys: Set<String> = ["oauthtoken", "accesstoken", "token"]
        let accountKeys: Set<String> = ["accountid", "userid", "id"]
        let loginKeys: Set<String> = ["login", "user", "username", "email"]

        guard let accessToken = findStringValue(in: entry, matching: tokenKeys) else { return nil }

        let accountIdString = findStringValue(in: entry, matching: accountKeys)
        let accountIdInt = findIntValue(in: entry, matching: accountKeys)
        let accountId = accountIdString ?? accountIdInt.map { String($0) }

        let login = findStringValue(in: entry, matching: loginKeys)

        return CopilotAuthAccount(
            accessToken: accessToken,
            accountId: accountId,
            login: login,
            authSource: authSource,
            source: source
        )
    }

    private func parseCopilotAccounts(from dict: [String: Any], source: CopilotAuthSource, authSource: String) -> [CopilotAuthAccount] {
        var accounts: [CopilotAuthAccount] = []

        if let account = copilotAccountFromEntry(dict, source: source, authSource: authSource) {
            accounts.append(account)
        }

        for value in dict.values {
            if let entry = value as? [String: Any],
               let account = copilotAccountFromEntry(entry, source: source, authSource: authSource) {
                accounts.append(account)
            }
        }

        return accounts
    }

    /// Read GitHub Copilot CLI credentials from macOS Keychain
    /// Service name: "copilot-cli", class: kSecClassGenericPassword
    /// Account format: "https://github.com:username"
    /// Password: GitHub OAuth token
    private func readCopilotCliKeychainAccounts() -> [CopilotAuthAccount] {
        let service = "copilot-cli"

        // Step 1: Query for all matching items to get their accounts
        let listQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]

        var listResult: AnyObject?
        let listStatus = SecItemCopyMatching(listQuery as CFDictionary, &listResult)

        guard listStatus == errSecSuccess else {
            if listStatus == errSecItemNotFound {
                logger.debug("[CopilotKeychain] No Keychain items found for service '\(service)'")
            } else {
                logger.warning("[CopilotKeychain] Failed to list Keychain items for '\(service)', status: \(listStatus)")
            }
            return []
        }

        // Get array of account attributes
        let items: [[String: Any]]
        if let dict = listResult as? [String: Any] {
            items = [dict]
        } else if let array = listResult as? [[String: Any]] {
            items = array
        } else {
            logger.warning("[CopilotKeychain] Unexpected result type when listing items")
            return []
        }

        var accounts: [CopilotAuthAccount] = []

        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String else {
                continue
            }

            guard let passwordData = readKeychainPasswordData(service: service, account: account),
                  let token = String(data: passwordData, encoding: .utf8),
                  !token.isEmpty else {
                logger.debug("[CopilotKeychain] Failed to get token for account '\(account)'")
                continue
            }

            // Parse username from account field (format: "https://github.com:username")
            var login: String?
            if let lastColon = account.lastIndex(of: ":") {
                let afterColon = account.index(after: lastColon)
                let candidate = String(account[afterColon...])
                if !candidate.isEmpty {
                    login = candidate
                }
            }

            accounts.append(
                CopilotAuthAccount(
                    accessToken: token,
                    accountId: nil,
                    login: login,
                    authSource: "Keychain (copilot-cli)",
                    source: .copilotCliKeychain
                )
            )
        }

        return accounts
    }

    /// Gets all GitHub Copilot token accounts (OpenCode auth + Copilot CLI Keychain + VS Code Copilot tokens)
    func getGitHubCopilotAccounts() -> [CopilotAuthAccount] {
        if let cached = queue.sync(execute: {
            if let cached = cachedCopilotAccounts,
               let timestamp = copilotAccountsCacheTimestamp,
               Date().timeIntervalSince(timestamp) < cacheValiditySeconds {
                return cached
            }
            return nil
        }) {
            return cached
        }

        var accounts: [CopilotAuthAccount] = []

        if let auth = readOpenCodeAuth(),
           let access = auth.githubCopilot?.access,
           !access.isEmpty {
            let authSource = openCodeAuthSourceLabel
            accounts.append(
                CopilotAuthAccount(
                    accessToken: access,
                    accountId: auth.githubCopilot?.accountId,
                    login: nil,
                    authSource: authSource,
                    source: .opencodeAuth
                )
            )
        }

        // Add Copilot CLI Keychain accounts
        accounts.append(contentsOf: readCopilotCliKeychainAccounts())

        for path in copilotTokenPaths() {
            guard let dict = readJSONDictionary(at: path) else { continue }
            let source: CopilotAuthSource = path.lastPathComponent == "apps.json" ? .vscodeApps : .vscodeHosts
            accounts.append(contentsOf: parseCopilotAccounts(from: dict, source: source, authSource: path.path))
        }

        let deduped = dedupeCopilotAccounts(accounts)
        
        logger.info("GitHub Copilot token accounts discovered: \(deduped.count)")
        queue.sync {
            cachedCopilotAccounts = deduped
            copilotAccountsCacheTimestamp = Date()
        }
        return deduped
    }

    private func dedupeCopilotAccounts(_ accounts: [CopilotAuthAccount]) -> [CopilotAuthAccount] {
        var byToken: [String: CopilotAuthAccount] = [:]
        for account in accounts {
            if let existing = byToken[account.accessToken] {
                let existingPriority = existing.source.priority
                let newPriority = account.source.priority
                if newPriority > existingPriority {
                    byToken[account.accessToken] = account
                }
            } else {
                byToken[account.accessToken] = account
            }
        }
        return Array(byToken.values)
    }

    // MARK: - OpenAI Account Discovery

    /// Gets all OpenAI accounts (OpenCode auth + codex-lb + Codex native auth)
    func makeOpenCodeOAuthAccount(_ oauth: OpenCodeAuth.OAuth, authSource: String) -> OpenAIAuthAccount {
        let metadata = resolvedOpenAIAuthMetadata(from: oauth)
        let fileExpiry = oauth.expires > 0 ? Date(timeIntervalSince1970: Double(oauth.expires) / 1000) : nil
        let expiresAt = [fileExpiry, metadata.tokenExpiry].compactMap { $0 }.min()
        return OpenAIAuthAccount(
            accessToken: oauth.access,
            accountId: metadata.accountId,
            externalUsageAccountId: metadata.overrideAccountId != metadata.accountId ? metadata.overrideAccountId : nil,
            email: metadata.email,
            authSource: authSource,
            sourceLabels: [openAISourceLabel(for: .opencodeAuth)],
            source: .opencodeAuth,
            credentialType: .oauthBearer,
            expiresAt: expiresAt
        )
    }

    func makeCodexOAuthAccount(_ tokens: CodexAuth.Tokens, authSource: String) -> OpenAIAuthAccount? {
        guard let access = normalizedNonEmpty(tokens.accessToken) else { return nil }
        let accessPayload = decodeOpenAIAccessTokenPayload(access)
        let idPayload = decodeOpenAIIDTokenPayload(tokens.idToken)
        return OpenAIAuthAccount(
            accessToken: access,
            accountId: normalizedNonEmpty(tokens.accountId) ?? normalizedNonEmpty(accessPayload?.auth?.chatGPTAccountId),
            externalUsageAccountId: nil,
            email: normalizedNonEmpty(idPayload?.email),
            authSource: authSource,
            sourceLabels: [openAISourceLabel(for: .codexAuth)],
            source: .codexAuth,
            credentialType: .oauthBearer,
            expiresAt: accessPayload?.exp.map { Date(timeIntervalSince1970: $0) }
        )
    }

    func getOpenAIAccounts(endpointMode: CodexEndpointMode? = nil) -> [OpenAIAuthAccount] {
        var accounts: [OpenAIAuthAccount] = []

        if let configuredAPIKey = getOpenAIProviderAPIKeyWithSource() {
            accounts.append(
                OpenAIAuthAccount(
                    accessToken: configuredAPIKey.key,
                    accountId: nil,
                    externalUsageAccountId: nil,
                    email: nil,
                    authSource: configuredAPIKey.source,
                    sourceLabels: ["OpenCode Config (API Key)"],
                    source: .opencodeAuth,
                    credentialType: .apiKey
                )
            )
        }

        if let oauth = readOpenCodeAuth()?.openai {
            accounts.append(makeOpenCodeOAuthAccount(oauth, authSource: openCodeAuthSourceLabel))
        }

        if let auth = readOpenCodeAuth(),
           let apiKey = auth.openaiAPIKey,
           !apiKey.key.isEmpty {
            let authSource = openCodeAuthSourceLabel
            accounts.append(
                OpenAIAuthAccount(
                    accessToken: apiKey.key,
                    accountId: nil,
                    externalUsageAccountId: nil,
                    email: nil,
                    authSource: authSource,
                    sourceLabels: ["OpenCode (API Key)"],
                    source: .opencodeAuth,
                    credentialType: .apiKey
                )
            )
        }

        let openCodeMultiAuthAccounts = readOpenAIMultiAuthFiles()
        if !openCodeMultiAuthAccounts.isEmpty {
            accounts.append(contentsOf: openCodeMultiAuthAccounts)
        }

        let openCodeAnthropicCodexAccounts = readOpenCodeAnthropicCodexAccountFiles()
        if !openCodeAnthropicCodexAccounts.isEmpty {
            accounts.append(contentsOf: openCodeAnthropicCodexAccounts)
        }

        let codexLBAccounts = readCodexLBOpenAIAccounts()
        if !codexLBAccounts.isEmpty {
            accounts.append(contentsOf: codexLBAccounts)
        }

        let codexAuthSource = homeDirectory
            .appendingPathComponent(".codex")
            .appendingPathComponent("auth.json")
            .path
        if let tokens = readCodexAuth()?.tokens,
           let account = makeCodexOAuthAccount(tokens, authSource: codexAuthSource) {
            accounts.append(account)
        }

        if let codexAuth = readCodexAuth(),
           codexAuth.tokens?.accessToken?.isEmpty != false,
           let apiKey = codexAuth.openaiAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !apiKey.isEmpty {
            accounts.append(
                OpenAIAuthAccount(
                    accessToken: apiKey,
                    accountId: nil,
                    externalUsageAccountId: nil,
                    email: nil,
                    authSource: codexAuthSource,
                    sourceLabels: ["Codex (API Key)"],
                    source: .codexAuth,
                    credentialType: .apiKey
                )
            )
        }

        let mode = endpointMode ?? getCodexEndpointConfiguration().mode
        let deduped = dedupeOpenAIAccounts(accounts, endpointMode: mode)
        logger.info("OpenAI accounts discovered: \(deduped.count)")
        return deduped
    }

    // MARK: - Gemini OAuth Auth File Reading (jenslys/opencode-gemini-auth)

    private struct GeminiRefreshParts {
        let refreshToken: String
        let projectId: String?
        let managedProjectId: String?
    }

    private func parseGeminiRefreshParts(_ refresh: String) -> GeminiRefreshParts {
        let trimmed = refresh.trimmingCharacters(in: .whitespacesAndNewlines)
        let segments = trimmed.split(separator: "|", omittingEmptySubsequences: false)
        let refreshToken = segments.indices.contains(0) ? String(segments[0]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let projectRaw = segments.indices.contains(1) ? String(segments[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let managedRaw = segments.indices.contains(2) ? String(segments[2]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return GeminiRefreshParts(
            refreshToken: refreshToken,
            projectId: projectRaw.isEmpty ? nil : projectRaw,
            managedProjectId: managedRaw.isEmpty ? nil : managedRaw
        )
    }

    private func geminiOAuthClientCredentials(for audience: String?) -> (clientId: String, clientSecret: String) {
        let normalizedAudience = normalizedNonEmpty(audience)
        if normalizedAudience == TokenManager.geminiAuthPluginClientId {
            return (TokenManager.geminiAuthPluginClientId, TokenManager.geminiAuthPluginClientSecret)
        }
        if normalizedAudience == TokenManager.geminiClientId {
            return (TokenManager.geminiClientId, TokenManager.geminiClientSecret)
        }
        return (TokenManager.geminiClientId, TokenManager.geminiClientSecret)
    }

    /// Thread-safe read of Gemini OAuth auth stored under "google" in OpenCode.
    func readGeminiOAuthAuth() -> GeminiOAuthAuth? {
        return queue.sync {
            if let cached = cachedGeminiOAuthAuth,
               let timestamp = geminiOAuthCacheTimestamp,
               Date().timeIntervalSince(timestamp) < cacheValiditySeconds {
                return cached
            }

            let fileManager = FileManager.default
            let stores = getOpenCodeAuthStores()

            for store in stores {
                let authPath = store.url
                guard fileManager.fileExists(atPath: authPath.path) else {
                    continue
                }

                guard fileManager.isReadableFile(atPath: authPath.path) else {
                    logger.warning("Auth store not readable at \(authPath.path)")
                    continue
                }
                do {
                    let data = try readOpenCodeAuthData(at: authPath, isDatabase: store.isDatabase)
                    let container = try JSONDecoder().decode(OpenCodeGeminiAuthContainer.self, from: data)
                    guard let geminiAuth = container.google else {
                        continue
                    }
                    guard geminiAuth.type?.lowercased() == "oauth" else {
                        continue
                    }
                    let refresh = geminiAuth.refresh?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard !refresh.isEmpty else {
                        logger.warning("Gemini OAuth entry exists but refresh token is empty in \(authPath.path)")
                        continue
                    }

                    lastFoundGeminiOAuthPath = authPath
                    cachedGeminiOAuthAuth = geminiAuth
                    geminiOAuthCacheTimestamp = Date()
                    logger.info("Successfully loaded Gemini OAuth auth from: \(authPath.path)")
                    return geminiAuth
                } catch {
                    logger.warning("Failed to parse Gemini OAuth auth at \(authPath.path): \(error.localizedDescription)")
                    continue
                }
            }

            lastFoundGeminiOAuthPath = nil
            cachedGeminiOAuthAuth = nil
            geminiOAuthCacheTimestamp = nil
            return nil
        }
    }

    private func geminiOAuthCredsPath() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini")
            .appendingPathComponent("oauth_creds.json")
    }

    /// Thread-safe read of Gemini CLI OAuth creds (~/.gemini/oauth_creds.json)
    func readGeminiOAuthCreds() -> GeminiOAuthCreds? {
        return queue.sync {
            if let cached = cachedGeminiOAuthCreds,
               let timestamp = geminiOAuthCredsCacheTimestamp,
               Date().timeIntervalSince(timestamp) < cacheValiditySeconds {
                return cached
            }

            let credsPath = geminiOAuthCredsPath()
            let fileManager = FileManager.default
            guard fileManager.fileExists(atPath: credsPath.path) else {
                lastFoundGeminiOAuthCredsPath = nil
                cachedGeminiOAuthCreds = nil
                geminiOAuthCredsCacheTimestamp = nil
                return nil
            }
            guard fileManager.isReadableFile(atPath: credsPath.path) else {
                logger.warning("Gemini oauth_creds.json is not readable at \(credsPath.path)")
                lastFoundGeminiOAuthCredsPath = nil
                cachedGeminiOAuthCreds = nil
                geminiOAuthCredsCacheTimestamp = nil
                return nil
            }

            do {
                let data = try Data(contentsOf: credsPath)
                let creds = try JSONDecoder().decode(GeminiOAuthCreds.self, from: data)
                lastFoundGeminiOAuthCredsPath = credsPath
                cachedGeminiOAuthCreds = creds
                geminiOAuthCredsCacheTimestamp = Date()
                logger.info("Successfully loaded Gemini OAuth creds from: \(credsPath.path)")
                return creds
            } catch {
                logger.warning("Failed to parse Gemini OAuth creds at \(credsPath.path): \(error.localizedDescription)")
                lastFoundGeminiOAuthCredsPath = nil
                cachedGeminiOAuthCreds = nil
                geminiOAuthCredsCacheTimestamp = nil
                return nil
            }
        }
    }

    private func decodeGeminiIDTokenPayload(_ idToken: String?) -> GeminiIDTokenPayload? {
        guard let token = normalizedNonEmpty(idToken) else {
            return nil
        }

        let parts = token.split(separator: ".")
        guard parts.count >= 2 else {
            return nil
        }

        let payload = String(parts[1])
        do {
            let data = try decodeBase64URL(payload)
            return try JSONDecoder().decode(GeminiIDTokenPayload.self, from: data)
        } catch {
            logger.warning("Failed to decode Gemini id_token payload: \(error.localizedDescription)")
            return nil
        }
    }

    private func decodeOpenAIIDTokenPayload(_ idToken: String?) -> OpenAIIDTokenPayload? {
        guard let token = normalizedNonEmpty(idToken) else {
            return nil
        }

        let parts = token.split(separator: ".")
        guard parts.count >= 2 else {
            return nil
        }

        let payload = String(parts[1])
        do {
            let data = try decodeBase64URL(payload)
            return try JSONDecoder().decode(OpenAIIDTokenPayload.self, from: data)
        } catch {
            logger.warning("Failed to decode OpenAI id_token payload: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Token Accessors

    /// Gets Anthropic (Claude) access token from OpenCode auth
    /// - Returns: Access token string if available, nil otherwise
    func getAnthropicAccessToken() -> String? {
        if let auth = readOpenCodeAuth(), let access = auth.anthropic?.access {
            return access
        }
        return getClaudeAccounts().first?.accessToken
    }

    /// Gets OpenAI access token, first from OpenCode auth, then falling back to Codex CLI native auth (~/.codex/auth.json)
    func getOpenAIAccessToken() -> String? {
        // Primary: OpenCode auth
        if let auth = readOpenCodeAuth(), let access = auth.openai?.access {
            return access
        }
        if let auth = readOpenCodeAuth(), let apiKey = auth.openaiAPIKey?.key {
            return apiKey
        }
        // Fallback: Codex CLI native auth (~/.codex/auth.json)
        if let codexAuth = readCodexAuth(), let access = codexAuth.tokens?.accessToken {
            logger.info("Using Codex native auth (~/.codex/auth.json) as fallback for OpenAI access token")
            return access
        }
        if let codexAuth = readCodexAuth(), let apiKey = codexAuth.openaiAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
            logger.info("Using Codex native auth API key (~/.codex/auth.json) as fallback for OpenAI access token")
            return apiKey
        }
        return nil
    }

    /// Gets OpenAI account ID, first from OpenCode auth, then falling back to Codex CLI native auth
    func getOpenAIAccountId() -> String? {
        // Primary: OpenCode auth
        if let auth = readOpenCodeAuth(),
           let accountId = resolvedOpenAIAuthMetadata(from: auth.openai).accountId {
            return accountId
        }
        // Fallback: Codex CLI native auth (~/.codex/auth.json)
        if let codexAuth = readCodexAuth(), let accountId = codexAuth.tokens?.accountId {
            logger.info("Using Codex native auth (~/.codex/auth.json) as fallback for OpenAI account ID")
            return accountId
        }
        return nil
    }

    /// Gets GitHub Copilot access token from OpenCode auth
    /// - Returns: Access token string if available, nil otherwise
    func getGitHubCopilotAccessToken() -> String? {
        if let auth = readOpenCodeAuth(), let access = auth.githubCopilot?.access {
            return access
        }
        return getGitHubCopilotAccounts().first?.accessToken
    }

    /// Fetches Copilot plan and quota info from GitHub internal API
    /// - Returns: CopilotPlanInfo if successful, nil otherwise
    func fetchCopilotPlanInfo(accessToken: String) async -> CopilotPlanInfo? {
        guard let url = URL(string: "https://api.github.com/copilot_internal/user") else {
            logger.error("Invalid Copilot API URL")
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("token \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("vscode/1.96.2", forHTTPHeaderField: "Editor-Version")
        request.setValue("2025-04-01", forHTTPHeaderField: "X-Github-Api-Version")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                logger.error("Invalid response type from Copilot API")
                return nil
            }

            guard httpResponse.statusCode == 200 else {
                logger.error("Copilot API returned status: \(httpResponse.statusCode)")
                if let responseBody = String(data: data, encoding: .utf8) {
                    let truncated = String(responseBody.prefix(256))
                    logger.debug("Copilot API error body (truncated): \(truncated)")
                }
                return nil
            }

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                logger.error("Failed to parse Copilot API response")
                return nil
            }

            let plan = json["copilot_plan"] as? String ?? json["plan"] as? String
            let userIdString = json["user_id"] as? String
            let userIdInt = json["user_id"] as? Int ?? (json["id"] as? Int)
            let userId = userIdString ?? userIdInt.map { String($0) }

            var resetDate: Date?

            // Parse quota_reset_date_utc (format: "2026-03-01T00:00:00.000Z")
            if let resetDateStr = json["quota_reset_date_utc"] as? String {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                resetDate = formatter.date(from: resetDateStr)

                if resetDate == nil {
                    let fallbackFormatter = ISO8601DateFormatter()
                    fallbackFormatter.formatOptions = [.withInternetDateTime]
                    resetDate = fallbackFormatter.date(from: resetDateStr)
                }
            }

            // Fallback to quota_reset_date (format: "2026-03-01")
            if resetDate == nil, let resetDateStr = json["quota_reset_date"] as? String {
                let dateFormatter = DateFormatter()
                dateFormatter.dateFormat = "yyyy-MM-dd"
                dateFormatter.timeZone = TimeZone(identifier: "UTC")
                resetDate = dateFormatter.date(from: resetDateStr)
            }

            // Additional fallback: limited_user_reset_date
            if resetDate == nil, let limitedReset = json["limited_user_reset_date"] as? String {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                resetDate = formatter.date(from: limitedReset)
                if resetDate == nil {
                    let fallbackFormatter = ISO8601DateFormatter()
                    fallbackFormatter.formatOptions = [.withInternetDateTime]
                    resetDate = fallbackFormatter.date(from: limitedReset)
                }
            }

            // Try multiple quota sources for different API versions
            let limitedUserQuotas = json["limited_user_quotas"] as? [String: Any]
            let monthlyQuotas = json["monthly_quotas"] as? [String: Any]
            let quotaSnapshots = json["quota_snapshots"] as? [String: Any]

            func quotaValue(_ dict: [String: Any]?, key: String) -> Int? {
                guard let dict = dict else { return nil }
                if let value = dict[key] as? Int { return value }
                if let value = dict[key] as? NSNumber { return value.intValue }
                if let value = dict[key] as? Double { return Int(value) }
                if let value = dict[key] as? String, let intValue = Int(value) { return intValue }
                return nil
            }

            // Legacy API format: monthly_quotas and limited_user_quotas
            let monthlyCompletions = quotaValue(monthlyQuotas, key: "completions")
            let monthlyChat = quotaValue(monthlyQuotas, key: "chat")
            let limitedCompletions = quotaValue(limitedUserQuotas, key: "completions")
            let limitedChat = quotaValue(limitedUserQuotas, key: "chat")

            // New API format: quota_snapshots (contains entitlement/remaining for each quota type)
            var snapshotEntitlement: Int?
            var snapshotRemaining: Int?
            if let snapshots = quotaSnapshots {
                // Sum up entitlement and remaining from all quota types
                var totalEntitlement = 0
                var totalRemaining = 0
                var hasUnlimited = false
                
                for (_, value) in snapshots {
                    if let quota = value as? [String: Any] {
                        // Check if this quota type is unlimited
                        if let unlimited = quota["unlimited"] as? Bool, unlimited {
                            hasUnlimited = true
                        }
                        
                        // Add entitlement and remaining
                        if let entitlement = quotaValue(quota, key: "entitlement"), entitlement > 0 {
                            totalEntitlement += entitlement
                        }
                        if let remaining = quotaValue(quota, key: "remaining") {
                            totalRemaining += remaining
                        }
                    }
                }
                
                if totalEntitlement > 0 {
                    snapshotEntitlement = totalEntitlement
                    snapshotRemaining = totalRemaining
                } else if hasUnlimited {
                    // Sentinel value so downstream guard (limit > 0) passes
                    // and usage = (Int.max - Int.max) / Int.max ≈ 0%
                    snapshotEntitlement = Int.max
                    snapshotRemaining = Int.max
                }
            }

            // Combine all quota sources with priority: snapshots > monthly > legacy
            let quotaLimit = snapshotEntitlement ?? monthlyCompletions ?? monthlyChat
                ?? ((monthlyCompletions != nil || monthlyChat != nil) ? (monthlyCompletions ?? 0) + (monthlyChat ?? 0) : nil)
            let quotaRemaining = snapshotRemaining ?? limitedCompletions ?? limitedChat
                ?? ((limitedCompletions != nil || limitedChat != nil) ? (limitedCompletions ?? 0) + (limitedChat ?? 0) : nil)

            if let resetDate = resetDate {
                logger.info("Copilot plan info fetched: \(plan ?? "unknown"), reset: \(resetDate)")
            } else {
                logger.warning("Copilot plan fetched but no reset date: \(plan ?? "unknown")")
            }

            return CopilotPlanInfo(
                plan: plan,
                quotaResetDateUTC: resetDate,
                quotaLimit: quotaLimit,
                quotaRemaining: quotaRemaining,
                userId: userId
            )
        } catch {
            logger.error("Failed to fetch Copilot plan info: \(error.localizedDescription)")
            return nil
        }
    }

    /// Fetches Copilot plan info using the primary token
    func fetchCopilotPlanInfo() async -> CopilotPlanInfo? {
        guard let accessToken = getGitHubCopilotAccessToken() else {
            logger.warning("No GitHub Copilot token available for plan info fetch")
            return nil
        }
        return await fetchCopilotPlanInfo(accessToken: accessToken)
    }

    /// Gets OpenRouter API key from OpenCode auth
    /// - Returns: API key string if available, nil otherwise
    func getOpenRouterAPIKey() -> String? {
        guard let auth = readOpenCodeAuth() else { return nil }
        return auth.openrouter?.key
    }

    /// Gets DeepSeek API key from OpenCode auth
    /// - Returns: API key string if available, nil otherwise
    func getDeepSeekAPIKey() -> String? {
        guard let auth = readOpenCodeAuth() else { return nil }
        return auth.deepseek?.key
    }

    /// Only send normal Kunavo inference keys to the fixed balance endpoint.
    /// An OAuth token or a custom provider with a matching name is not sufficient.
    func getKunavoAPIKey() -> String? {
        guard let entry = readOpenCodeAuth()?.kunavo,
              entry.type == "api" || entry.type == "apiKey",
              entry.key.hasPrefix("sk-kn-"), !entry.key.hasPrefix("sk-kn-mgmt-"),
              entry.key.count > "sk-kn-".count,
              entry.key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            return nil
        }
        return entry.key
    }

    func getOpenCodeAPIKey() -> String? {
        guard let auth = readOpenCodeAuth() else { return nil }
        return auth.opencode?.key
    }

    func getOpenCodeGoAPIKey() -> String? {
        guard let auth = readOpenCodeAuth() else { return nil }
        return auth.openCodeGo?.key
    }

    func getKimiAPIKey() -> String? {
        guard let auth = readOpenCodeAuth() else { return nil }
        return auth.kimiForCoding?.key
    }

    func getMiniMaxCodingPlanAPIKey() -> String? {
        guard let auth = readOpenCodeAuth() else { return nil }
        return auth.minimaxCodingPlan?.key
    }

    func getZaiCodingPlanAPIKey() -> String? {
        guard let auth = readOpenCodeAuth() else { return nil }
        return auth.zaiCodingPlan?.key
    }

    func getNanoGptAPIKey() -> String? {
        guard let auth = readOpenCodeAuth() else { return nil }
        return auth.nanoGpt?.key
    }

    func getSyntheticAPIKey() -> String? {
        guard let auth = readOpenCodeAuth() else { return nil }
        return auth.synthetic?.key
    }

    func getChutesAPIKey() -> String? {
        guard let auth = readOpenCodeAuth() else { return nil }
        return auth.chutes?.key
    }

    func getTavilyAPIKey() -> String? {
        return getTavilyAPIKeyWithSource()?.key
    }

    func getBraveSearchAPIKey() -> String? {
        return getBraveSearchAPIKeyWithSource()?.key
    }

    func getTavilyAPIKeyWithSource() -> (key: String, source: String)? {
        let config = readOpenCodeConfigJSON()
        let searchKeys = readSearchKeysJSON()

        return resolvedSearchAPIKey(
            configSource: SearchAPIKeyLookupSource(
                dictionary: config,
                sourcePath: lastFoundOpenCodeConfigPath?.path,
                paths: [
                    ["mcp", "tavily-search", "environment", "TAVILY_API_KEY"],
                    ["mcp", "tavily-search", "headers", "Authorization"],
                    ["mcp", "tavily-search", "headers", "X-API-Key"],
                    ["mcp", "tavily", "environment", "TAVILY_API_KEY"],
                    ["mcp", "tavily", "headers", "Authorization"],
                    ["mcp", "tavily", "headers", "X-API-Key"]
                ],
                fallbackSourceName: "opencode.json"
            ),
            searchKeysSource: SearchAPIKeyLookupSource(
                dictionary: searchKeys,
                sourcePath: lastFoundSearchKeysPath?.path,
                paths: [
                    ["tavily", "apiKey"],
                    ["tavily", "authorization"],
                    ["tavily", "xApiKey"],
                    ["TAVILY_API_KEY"]
                ],
                fallbackSourceName: "search-keys.json"
            ),
            directEnvironmentVariable: "TAVILY_API_KEY"
        )
    }

    func getBraveSearchAPIKeyWithSource() -> (key: String, source: String)? {
        let config = readOpenCodeConfigJSON()
        let searchKeys = readSearchKeysJSON()

        return resolvedSearchAPIKey(
            configSource: SearchAPIKeyLookupSource(
                dictionary: config,
                sourcePath: lastFoundOpenCodeConfigPath?.path,
                paths: [
                    ["mcp", "brave-search", "environment", "BRAVE_API_KEY"],
                    ["mcp", "brave-search", "headers", "X-Subscription-Token"]
                ],
                fallbackSourceName: "opencode.json"
            ),
            searchKeysSource: SearchAPIKeyLookupSource(
                dictionary: searchKeys,
                sourcePath: lastFoundSearchKeysPath?.path,
                paths: [
                    ["brave-search", "apiKey"],
                    ["brave-search", "subscriptionToken"],
                    ["BRAVE_API_KEY"]
                ],
                fallbackSourceName: "search-keys.json"
            ),
            directEnvironmentVariable: "BRAVE_API_KEY"
        )
    }

    /// Gets Gemini refresh token from discovered Gemini account sources
    /// - Returns: Refresh token string if available, nil otherwise
    func getGeminiRefreshToken() -> String? {
        return getAllGeminiAccounts().first?.refreshToken
    }

    /// Gets Gemini account email from discovered Gemini account sources
    /// - Returns: Email string if available, nil otherwise
    func getGeminiAccountEmail() -> String? {
        return getAllGeminiAccounts().first?.email
    }

    func standaloneGeminiAccount(
        from oauthCreds: GeminiOAuthCreds,
        authSource: String,
        environmentProjectId: String?
    ) -> GeminiAuthAccount? {
        guard let refreshToken = normalizedNonEmpty(oauthCreds.refreshToken) else {
            return nil
        }

        let identity = decodeGeminiIDTokenPayload(oauthCreds.idToken)
        let client = geminiOAuthClientCredentials(for: normalizedNonEmpty(identity?.audience))
        return GeminiAuthAccount(
            index: 0,
            accountId: normalizedNonEmpty(identity?.sub),
            email: normalizedNonEmpty(identity?.email),
            refreshToken: refreshToken,
            projectId: GeminiProjectPolicy.resolveStandalone(
                projectId: oauthCreds.projectId,
                quotaProjectId: oauthCreds.quotaProjectId,
                environmentProjectId: environmentProjectId
            ),
            authSource: authSource,
            sourceLabels: [geminiSourceLabel(for: .oauthCreds)],
            clientId: client.clientId,
            clientSecret: client.clientSecret,
            source: .oauthCreds
        )
    }

    /// Gets all Gemini accounts (NoeFabris/opencode-antigravity-auth + jenslys/opencode-gemini-auth)
    /// and enriches account identity metadata from ~/.gemini/oauth_creds.json when available.
    func getAllGeminiAccounts() -> [GeminiAuthAccount] {
        var accounts: [GeminiAuthAccount] = []
        let oauthCreds = readGeminiOAuthCreds()
        let oauthCredsPayload = decodeGeminiIDTokenPayload(oauthCreds?.idToken)
        let oauthCredsAccountId = normalizedNonEmpty(oauthCredsPayload?.sub)
        let oauthCredsEmail = normalizedNonEmpty(oauthCredsPayload?.email)
        let oauthCredsRefreshToken = normalizedNonEmpty(oauthCreds?.refreshToken)
        let oauthCredsAudience = normalizedNonEmpty(oauthCredsPayload?.audience)
        let geminiOAuthCredsSource = lastFoundGeminiOAuthCredsPath?.path ?? geminiOAuthCredsPath().path

        if oauthCreds != nil {
            logger.info(
                """
                Gemini oauth_creds.json discovered: refresh=\(oauthCredsRefreshToken != nil ? "YES" : "NO"), \
                accountId=\(oauthCredsAccountId != nil ? "YES" : "NO"), \
                email=\(oauthCredsEmail != nil ? "YES" : "NO"), \
                audience=\(oauthCredsAudience ?? "unknown")
                """
            )
        }

        if let geminiAuth = readGeminiOAuthAuth() {
            let refresh = geminiAuth.refresh?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let parts = parseGeminiRefreshParts(refresh)
            if !parts.refreshToken.isEmpty {
                let projectId = parts.projectId ?? parts.managedProjectId ?? ""
                if projectId.isEmpty {
                    logger.warning("Gemini OAuth auth found but project ID is missing")
                }
                let authSource = lastFoundGeminiOAuthPath?.path ?? "auth.json"
                accounts.append(
                    GeminiAuthAccount(
                        index: 0,
                        accountId: nil,
                        email: nil,
                        refreshToken: parts.refreshToken,
                        projectId: projectId,
                        authSource: authSource,
                        sourceLabels: [geminiSourceLabel(for: .opencodeAuth)],
                        clientId: TokenManager.geminiAuthPluginClientId,
                        clientSecret: TokenManager.geminiAuthPluginClientSecret,
                        source: .opencodeAuth
                    )
                )
            } else {
                logger.warning("Gemini OAuth refresh token missing or empty")
            }
        }

        if let antigravity = readAntigravityAccounts(), !antigravity.accounts.isEmpty {
            let authSource = antigravityAccountsPath().path
            let antigravityAccounts = antigravity.accounts.enumerated().compactMap { index, account -> GeminiAuthAccount? in
                if account.enabled == false {
                    logger.info("Skipping disabled Antigravity account at index \(index)")
                    return nil
                }

                let refreshToken = account.refreshToken?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if refreshToken.isEmpty {
                    logger.warning("Skipping Antigravity account at index \(index): missing refresh token")
                    return nil
                }

                let projectId = GeminiProjectPolicy.resolve(
                    primary: account.projectId,
                    fallback: account.managedProjectId
                )
                if projectId == GeminiProjectPolicy.fallbackProjectId {
                    logger.info("Antigravity account at index \(index) has no project ID; using default project fallback")
                }

                let normalizedEmail = normalizedNonEmpty(account.email)
                let isRefreshTokenMatch = oauthCredsRefreshToken == refreshToken
                let isEmailMatch: Bool = {
                    guard let lhs = normalizedEmail?.lowercased(),
                          let rhs = oauthCredsEmail?.lowercased() else {
                        return false
                    }
                    return lhs == rhs
                }()
                let matchedOAuthCreds = isRefreshTokenMatch || isEmailMatch

                var sourceLabels = [geminiSourceLabel(for: .antigravity)]
                let mergedAccountId: String?
                let mergedEmail: String?
                if matchedOAuthCreds {
                    sourceLabels = mergeSourceLabels(sourceLabels, [geminiSourceLabel(for: .oauthCreds)])
                    mergedAccountId = oauthCredsAccountId
                    mergedEmail = normalizedEmail ?? oauthCredsEmail
                } else {
                    mergedAccountId = nil
                    mergedEmail = normalizedEmail
                }

                return GeminiAuthAccount(
                    index: index,
                    accountId: mergedAccountId,
                    email: mergedEmail,
                    refreshToken: refreshToken,
                    projectId: projectId,
                    authSource: authSource,
                    sourceLabels: sourceLabels,
                    clientId: TokenManager.geminiClientId,
                    clientSecret: TokenManager.geminiClientSecret,
                    source: .antigravity
                )
            }
            accounts.append(contentsOf: antigravityAccounts)
        }

        if accounts.isEmpty,
           let oauthCreds,
           let standaloneAccount = standaloneGeminiAccount(
               from: oauthCreds,
               authSource: geminiOAuthCredsSource,
               environmentProjectId: ProcessInfo.processInfo.environment["GEMINI_PROJECT_ID"]
           ) {
            accounts.append(standaloneAccount)
            if standaloneAccount.projectId == GeminiProjectPolicy.fallbackProjectId {
                logger.info("Gemini oauth_creds.json has no project ID; using default project fallback")
            }
            logger.info("Gemini oauth_creds.json used as standalone account source")
        }

        if accounts.isEmpty {
            return []
        }

        return accounts.enumerated().map { index, account in
            GeminiAuthAccount(
                index: index,
                accountId: account.accountId,
                email: account.email,
                refreshToken: account.refreshToken,
                projectId: account.projectId,
                authSource: account.authSource,
                sourceLabels: account.sourceLabels,
                clientId: account.clientId,
                clientSecret: account.clientSecret,
                source: account.source
            )
        }
    }

    /// Gets the count of registered Gemini accounts
    func getGeminiAccountCount() -> Int {
        return getAllGeminiAccounts().count
    }

    // MARK: - Gemini OAuth Token Refresh

    /// Public Google OAuth client credentials for CLI/installed apps
    /// These are NOT secrets - they are public client IDs/secrets for installed applications
    /// See: https://developers.google.com/identity/protocols/oauth2/native-app
    private static let geminiClientId = "1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com"
    private static let geminiClientSecret = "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"
    
    /// OAuth client used by jenslys/opencode-gemini-auth plugin
    private static let geminiAuthPluginClientId = "681255809395-oo8ft2oprdrnp9e3aqf6av3hmdib135j.apps.googleusercontent.com"
    private static let geminiAuthPluginClientSecret = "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"

    /// Requests a Gemini OAuth access token and preserves typed OAuth failures.
    /// - Parameters:
    ///   - refreshToken: The refresh token from Antigravity accounts
    ///   - clientId: Google OAuth client ID (default: public CLI client ID)
    ///   - clientSecret: Google OAuth client secret (default: public CLI client secret)
    ///   - session: URL session used for the token request
    /// - Returns: New access token if successful
    func requestGeminiAccessToken(
        refreshToken: String,
        clientId: String = TokenManager.geminiClientId,
        clientSecret: String = TokenManager.geminiClientSecret,
        session: URLSession = .shared
    ) async throws -> String {
        let endpoint = "https://oauth2.googleapis.com/token"

        guard let url = URL(string: endpoint) else {
            throw GeminiOAuthRefreshError.invalidResponse
        }

        // Build request body
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "client_secret", value: clientSecret),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]

        guard let bodyString = components.query else {
            throw GeminiOAuthRefreshError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = bodyString.data(using: .utf8)

        do {
            let (data, response) = try await session.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw GeminiOAuthRefreshError.invalidResponse
            }

            guard httpResponse.statusCode == 200 else {
                let payload = try? JSONDecoder().decode(GeminiOAuthErrorResponse.self, from: data)
                throw GeminiOAuthRefreshError.rejected(
                    statusCode: httpResponse.statusCode,
                    code: payload?.error,
                    message: payload?.errorDescription
                )
            }

            guard let tokenResponse = try? JSONDecoder().decode(GeminiTokenResponse.self, from: data),
                  !tokenResponse.access_token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw GeminiOAuthRefreshError.invalidTokenResponse
            }

            return tokenResponse.access_token
        } catch let error as GeminiOAuthRefreshError {
            throw error
        } catch {
            throw GeminiOAuthRefreshError.transport(error.localizedDescription)
        }
    }

    /// Refreshes Gemini OAuth access token using refresh token.
    /// - Returns: New access token if successful, nil otherwise
    func refreshGeminiAccessToken(
        refreshToken: String,
        clientId: String = TokenManager.geminiClientId,
        clientSecret: String = TokenManager.geminiClientSecret
    ) async -> String? {
        do {
            let accessToken = try await requestGeminiAccessToken(
                refreshToken: refreshToken,
                clientId: clientId,
                clientSecret: clientSecret
            )
            logger.info("Successfully refreshed Gemini access token")
            return accessToken
        } catch {
            logger.error("Failed to refresh Gemini token: \(error.localizedDescription)")
            return nil
        }
    }

    /// Convenience method to refresh Gemini token using stored refresh token
    /// - Returns: New access token if successful, nil otherwise
    func refreshGeminiAccessTokenFromStorage() async -> String? {
        guard let account = getAllGeminiAccounts().first else {
            logger.warning("No Gemini refresh token found in storage")
            return nil
        }

        return await refreshGeminiAccessToken(
            refreshToken: account.refreshToken,
            clientId: account.clientId,
            clientSecret: account.clientSecret
        )
    }

    // MARK: - Debug Environment Info

    private func gitHubCopilotTokenStatusLine() -> String {
        let discovered = getGitHubCopilotAccounts()
        if !discovered.isEmpty {
            var labels: [String] = []
            for account in discovered {
                let raw =
                    account.login?.nilIfEmpty
                    ?? account.accountId?.nilIfEmpty
                    ?? "unknown"
                if !raw.isEmpty, !labels.contains(raw) {
                    labels.append(raw)
                }
            }
            let suffix = labels.isEmpty ? "" : ": " + labels.joined(separator: ", ")
            return "  [GitHub Copilot] CONFIGURED (\(discovered.count) account(s)\(suffix))"
        }
        if let auth = readOpenCodeAuth(),
           let token = auth.githubCopilot?.access.trimmingCharacters(in: .whitespacesAndNewlines),
           !token.isEmpty {
            return "  [GitHub Copilot] CONFIGURED (OpenCode)"
        }
        return "  [GitHub Copilot] NOT CONFIGURED"
    }

    private func effectiveGitHubCopilotDiscoverySummary() -> String {
        let discovered = getGitHubCopilotAccounts()
        guard !discovered.isEmpty else { return "NOT FOUND" }
        let parts = discovered.map { account in
            let id =
                account.login?.nilIfEmpty
                ?? account.accountId?.nilIfEmpty
                ?? "unknown"
            return "\(id) via \(account.source.description)"
        }
        return "FOUND (\(discovered.count) account(s): \(parts.joined(separator: ", ")))"
    }

    private func authDiscoverySummaryLines() -> [String] {
        let fileManager = FileManager.default
        let homeDir = fileManager.homeDirectoryForCurrentUser
        let openCodeAuth = readOpenCodeAuth()
        let openCodePath = openCodeAuthSourceLabel

        var lines: [String] = []
        lines.append("Auth Discovery Summary:")
        lines.append(String(repeating: "─", count: 40))

        func shortPath(_ path: String) -> String {
            let homePath = homeDir.path
            if path.hasPrefix(homePath) {
                let suffix = path.dropFirst(homePath.count)
                return "~\(suffix)"
            }
            return path
        }

        func tokenStatus(hasAuth: Bool, token: String?, accountId: String?) -> String {
            guard hasAuth else { return "NOT FOUND" }
            guard let token = token, !token.isEmpty else { return "MISSING TOKEN" }
            let accountIdStatus = (accountId == nil || accountId?.isEmpty == true) ? "NO" : "YES"
            return "FOUND (token, accountId: \(accountIdStatus))"
        }

        func fileStatus(path: URL, tokenKeys: Set<String>) -> String {
            if !fileManager.fileExists(atPath: path.path) {
                return "NOT FOUND"
            }
            guard let dict = readJSONDictionary(at: path) else {
                return "UNREADABLE"
            }
            let hasToken = findStringValue(in: dict, matching: tokenKeys) != nil
            return hasToken ? "FOUND" : "MISSING TOKEN"
        }

        func keychainStatus(service: String, tokenKeys: Set<String>) -> String {
            guard let dict = readKeychainJSON(service: service) else { return "NOT FOUND" }
            let hasToken = findStringValue(in: dict, matching: tokenKeys) != nil
            return hasToken ? "FOUND" : "MISSING TOKEN"
        }

        func copilotFileStatus(path: URL) -> String {
            if !fileManager.fileExists(atPath: path.path) {
                return "NOT FOUND"
            }
            guard let dict = readJSONDictionary(at: path) else {
                return "UNREADABLE"
            }
            let source: CopilotAuthSource = path.lastPathComponent == "apps.json" ? .vscodeApps : .vscodeHosts
            let accounts = parseCopilotAccounts(from: dict, source: source, authSource: path.path)
            if accounts.isEmpty {
                return "FOUND (no token entries)"
            }
            return "FOUND (\(accounts.count) account(s))"
        }

        func browserCookieStatus() -> String {
            do {
                _ = try BrowserCookieService.shared.getGitHubCookies()
                return "AVAILABLE"
            } catch {
                return "NOT AVAILABLE"
            }
        }

        lines.append("[ChatGPT]")
        let openCodeOpenAIMetadata = resolvedOpenAIAuthMetadata(from: openCodeAuth?.openai)
        let openAIStatus = tokenStatus(
            hasAuth: openCodeAuth?.openai != nil || openCodeAuth?.openaiAPIKey != nil,
            token: openCodeAuth?.openai?.access ?? openCodeAuth?.openaiAPIKey?.key,
            accountId: openCodeOpenAIMetadata.accountId ?? openCodeOpenAIMetadata.overrideAccountId
        )
        lines.append("  OpenCode (\(shortPath(openCodePath))): \(openAIStatus)")

        let openCodeMultiAuthPaths = openCodeMultiAuthPaths()
        let existingOpenCodeMultiAuthPaths = openCodeMultiAuthPaths.filter { fileManager.fileExists(atPath: $0.path) }
        if existingOpenCodeMultiAuthPaths.isEmpty {
            let defaultOpenCodeAuth = homeDir.appendingPathComponent(".opencode").appendingPathComponent("auth").appendingPathComponent("openai.json")
            let defaultOpenCodeAccounts = homeDir.appendingPathComponent(".opencode").appendingPathComponent("openai-codex-accounts.json")
            lines.append("  oc-chatgpt-multi-auth auth (\(shortPath(defaultOpenCodeAuth.path))): NOT FOUND")
            lines.append("  oc-chatgpt-multi-auth accounts (\(shortPath(defaultOpenCodeAccounts.path))): NOT FOUND")
        } else {
            for path in existingOpenCodeMultiAuthPaths {
                let accountCount = readOpenAIMultiAuthFiles(at: [path]).count
                let label = path.lastPathComponent == "openai.json"
                    ? "oc-chatgpt-multi-auth auth"
                    : "oc-chatgpt-multi-auth accounts"
                lines.append("  \(label) (\(shortPath(path.path))): FOUND (\(accountCount) account(s))")
            }
        }

        let codexAuthPath = homeDir.appendingPathComponent(".codex").appendingPathComponent("auth.json")
        if fileManager.fileExists(atPath: codexAuthPath.path) {
            if let codexAuth = readCodexAuth() {
                let status = tokenStatus(
                    hasAuth: true,
                    token: codexAuth.tokens?.accessToken,
                    accountId: codexAuth.tokens?.accountId
                )
                lines.append("  Codex auth.json (\(shortPath(codexAuthPath.path))): \(status)")
            } else {
                lines.append("  Codex auth.json (\(shortPath(codexAuthPath.path))): PARSE FAILED")
            }
        } else {
            lines.append("  Codex auth.json (\(shortPath(codexAuthPath.path))): NOT FOUND")
        }

        let codexLBAccounts = readCodexLBOpenAIAccounts()
        let codexLBCandidates = codexLBStorageCandidates()
        let codexLBExistingCandidate = codexLBCandidates.first {
            fileManager.fileExists(atPath: $0.databaseURL.path) || fileManager.fileExists(atPath: $0.keyURL.path)
        }
        if let storePath = lastFoundCodexLBStorePath,
           let keyPath = lastFoundCodexLBKeyPath {
            lines.append(
                "  codex-lb store.db (\(shortPath(storePath.path))): FOUND (\(codexLBAccounts.count) account(s))"
            )
            lines.append("  codex-lb encryption.key (\(shortPath(keyPath.path))): FOUND")
        } else if let candidate = codexLBExistingCandidate {
            let dbStatus: String
            if !fileManager.fileExists(atPath: candidate.databaseURL.path) {
                dbStatus = "NOT FOUND"
            } else if !fileManager.isReadableFile(atPath: candidate.databaseURL.path) {
                dbStatus = "UNREADABLE"
            } else {
                dbStatus = "FOUND"
            }

            let keyStatus: String
            if !fileManager.fileExists(atPath: candidate.keyURL.path) {
                keyStatus = "NOT FOUND"
            } else if !fileManager.isReadableFile(atPath: candidate.keyURL.path) {
                keyStatus = "UNREADABLE"
            } else {
                keyStatus = "FOUND"
            }

            lines.append("  codex-lb store.db (\(shortPath(candidate.databaseURL.path))): \(dbStatus)")
            lines.append("  codex-lb encryption.key (\(shortPath(candidate.keyURL.path))): \(keyStatus)")
            if dbStatus == "FOUND", keyStatus == "FOUND" {
                lines.append("  codex-lb accounts: 0 decryptable account(s)")
            }
        } else {
            let defaultCodexLBStore = homeDir.appendingPathComponent(".codex-lb").appendingPathComponent("store.db")
            let defaultCodexLBKey = homeDir.appendingPathComponent(".codex-lb").appendingPathComponent("encryption.key")
            lines.append("  codex-lb store.db (\(shortPath(defaultCodexLBStore.path))): NOT FOUND")
            lines.append("  codex-lb encryption.key (\(shortPath(defaultCodexLBKey.path))): NOT FOUND")
        }

        lines.append("")
        lines.append("[Claude]")
        lines.append("  OpenCode (\(shortPath(openCodePath))): \(tokenStatus(hasAuth: openCodeAuth != nil, token: openCodeAuth?.anthropic?.access, accountId: openCodeAuth?.anthropic?.accountId))")
        let claudeTokenKeys: Set<String> = ["accesstoken", "access", "oauthtoken", "token"]
        let claudeKeychainPrimary = "Claude Code-credentials"
        let claudeKeychainSecondary = "Claude Code"
        lines.append("  Claude Code Keychain (\(claudeKeychainPrimary)): \(keychainStatus(service: claudeKeychainPrimary, tokenKeys: claudeTokenKeys))")
        lines.append("  Claude Code Keychain (\(claudeKeychainSecondary)): \(keychainStatus(service: claudeKeychainSecondary, tokenKeys: claudeTokenKeys))")

        if let anthropicAuthPath = claudeAnthropicAuthPaths().first {
            let anthropicAccounts = readClaudeAnthropicAuthFiles(at: [anthropicAuthPath])
            if anthropicAccounts.isEmpty {
                lines.append("  opencode-anthropic-auth accounts.json (\(shortPath(anthropicAuthPath.path))): \(fileStatus(path: anthropicAuthPath, tokenKeys: claudeTokenKeys))")
            } else {
                lines.append("  opencode-anthropic-auth accounts.json (\(shortPath(anthropicAuthPath.path))): FOUND (\(anthropicAccounts.count) account(s))")
            }
        }

        let claudePaths = claudeCodeAuthPaths()
        if let configPath = claudePaths.first {
            lines.append("  Claude Code auth.json (\(shortPath(configPath.path))): \(fileStatus(path: configPath, tokenKeys: claudeTokenKeys))")
        }

        lines.append("")
        lines.append("[GitHub Copilot]")
        lines.append("  OpenCode (\(shortPath(openCodePath))): \(tokenStatus(hasAuth: openCodeAuth != nil, token: openCodeAuth?.githubCopilot?.access, accountId: openCodeAuth?.githubCopilot?.accountId))")

        // Copilot CLI Keychain status
        let copilotCliKeychainAccounts = readCopilotCliKeychainAccounts()
        let copilotCliStatus = copilotCliKeychainAccounts.isEmpty ? "NOT FOUND" : "FOUND (\(copilotCliKeychainAccounts.count) account(s))"
        lines.append("  Copilot CLI Keychain (copilot-cli): \(copilotCliStatus)")

        let copilotBase = homeDir
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("github-copilot")
        let copilotHosts = copilotBase.appendingPathComponent("hosts.json")
        let copilotApps = copilotBase.appendingPathComponent("apps.json")
        lines.append("  VS Code hosts.json (\(shortPath(copilotHosts.path))): \(copilotFileStatus(path: copilotHosts))")
        lines.append("  VS Code apps.json (\(shortPath(copilotApps.path))): \(copilotFileStatus(path: copilotApps))")
        lines.append("  Browser Cookies: \(browserCookieStatus())")
        lines.append("  Effective Copilot Discovery: \(effectiveGitHubCopilotDiscoverySummary())")

        lines.append("")
        lines.append("[Gemini CLI]")
        let geminiAuth = readGeminiOAuthAuth()
        let geminiAuthPath = lastFoundGeminiOAuthPath?.path ?? "auth.json"
        if let geminiAuth = geminiAuth, let refresh = geminiAuth.refresh, !refresh.isEmpty {
            lines.append("  OpenCode (google.oauth, jenslys/opencode-gemini-auth, \(shortPath(geminiAuthPath))): FOUND")
        } else {
            lines.append("  OpenCode (google.oauth, jenslys/opencode-gemini-auth, \(shortPath(geminiAuthPath))): NOT FOUND")
        }
        let geminiOAuthCreds = readGeminiOAuthCreds()
        let geminiOAuthCredsPath = lastFoundGeminiOAuthCredsPath?.path ?? geminiOAuthCredsPath().path
        if let geminiOAuthCreds {
            let refreshStatus = normalizedNonEmpty(geminiOAuthCreds.refreshToken) == nil ? "MISSING REFRESH TOKEN" : "FOUND"
            let payload = decodeGeminiIDTokenPayload(geminiOAuthCreds.idToken)
            let accountIdStatus = normalizedNonEmpty(payload?.sub) == nil ? "NO" : "YES"
            let emailStatus = normalizedNonEmpty(payload?.email) == nil ? "NO" : "YES"
            lines.append("  Gemini oauth_creds.json (\(shortPath(geminiOAuthCredsPath))): \(refreshStatus) (accountId: \(accountIdStatus), email: \(emailStatus))")
        } else {
            lines.append("  Gemini oauth_creds.json (\(shortPath(geminiOAuthCredsPath))): NOT FOUND")
        }
        if let accounts = readAntigravityAccounts() {
            lines.append("  Antigravity accounts (NoeFabris/opencode-antigravity-auth, \(shortPath(antigravityAccountsPath().path))): FOUND (\(accounts.accounts.count) account(s))")
        } else {
            lines.append("  Antigravity accounts (NoeFabris/opencode-antigravity-auth, \(shortPath(antigravityAccountsPath().path))): NOT FOUND")
        }

        lines.append(String(repeating: "─", count: 40))
        return lines
    }

    /// Returns debug environment info as a string for error dialogs
    func getDebugEnvironmentInfo() -> String {
        let fileManager = FileManager.default
        let homeDir = fileManager.homeDirectoryForCurrentUser

        var debugLines: [String] = []
        debugLines.append("Environment Info:")
        debugLines.append(String(repeating: "─", count: 40))

        // 1. Report the selected OpenCode credential stores.
        debugLines.append("")
        debugLines.append("Auth File Search:")
        debugLines.append(contentsOf: openCodeAuthStoreDiagnostics().map { "  " + $0 })

        // 2. Check ~/.config/opencode directory (antigravity-accounts.json)
        debugLines.append("")
        debugLines.append("Config Directory (~/.config/opencode):")
        let configDir = homeDir
            .appendingPathComponent(".config")
            .appendingPathComponent("opencode")

        if fileManager.fileExists(atPath: configDir.path) {
            if let contents = try? fileManager.contentsOfDirectory(atPath: configDir.path) {
                debugLines.append("  [EXISTS] \(contents.count) item(s)")
                for item in contents.sorted() {
                    var isDir: ObjCBool = false
                    let itemPath = configDir.appendingPathComponent(item).path
                    fileManager.fileExists(atPath: itemPath, isDirectory: &isDir)
                    let typeIndicator = isDir.boolValue ? "[DIR]" : "[FILE]"
                    debugLines.append("    \(typeIndicator) \(item)")
                }
            } else {
                debugLines.append("  [UNREADABLE] Unable to list contents (permission denied or error)")
            }
        } else {
            debugLines.append("  [NOT FOUND]")
        }

        // 3. Token availability summary (without revealing actual tokens)
        debugLines.append("")
        debugLines.append("Token Status:")
        if let auth = readOpenCodeAuth() {
            debugLines.append("  [Anthropic] \(auth.anthropic != nil ? "CONFIGURED" : "NOT CONFIGURED")")
            debugLines.append("  [OpenAI] \((auth.openai != nil || auth.openaiAPIKey != nil) ? "CONFIGURED" : "NOT CONFIGURED")")
            debugLines.append(gitHubCopilotTokenStatusLine())
            debugLines.append("  [OpenRouter] \(auth.openrouter != nil ? "CONFIGURED" : "NOT CONFIGURED")")
            debugLines.append("  [OpenCode] \(auth.opencode != nil ? "CONFIGURED" : "NOT CONFIGURED")")
            debugLines.append("  [OpenCode Go] \(auth.openCodeGo != nil ? "CONFIGURED" : "NOT CONFIGURED")")
            debugLines.append("  [Kimi] \(auth.kimiForCoding != nil ? "CONFIGURED" : "NOT CONFIGURED")")
            debugLines.append("  [MiniMax Coding Plan] \(auth.minimaxCodingPlan != nil ? "CONFIGURED" : "NOT CONFIGURED")")
            debugLines.append("  [Z.AI Coding Plan] \(auth.zaiCodingPlan != nil ? "CONFIGURED" : "NOT CONFIGURED")")
            debugLines.append("  [Nano-GPT] \(auth.nanoGpt != nil ? "CONFIGURED" : "NOT CONFIGURED")")
        } else {
            debugLines.append("  [OpenCode credentials] PARSE FAILED or NOT FOUND")
        }

        // 4. Antigravity accounts
        if let accounts = readAntigravityAccounts() {
            let activeIndexText: String
            if let activeIndex = accounts.activeIndex {
                let invalidMarker = activeIndex < 0 || activeIndex >= accounts.accounts.count ? " (INVALID)" : ""
                activeIndexText = "\(activeIndex)\(invalidMarker)"
            } else {
                activeIndexText = "n/a"
            }
            debugLines.append("  [Antigravity] \(accounts.accounts.count) account(s), active index: \(activeIndexText)")
        } else {
            debugLines.append("  [Antigravity] NOT CONFIGURED")
        }
        if let geminiOAuthCreds = readGeminiOAuthCreds() {
            let refreshStatus = normalizedNonEmpty(geminiOAuthCreds.refreshToken) == nil ? "NO" : "YES"
            let payload = decodeGeminiIDTokenPayload(geminiOAuthCreds.idToken)
            let accountIdStatus = normalizedNonEmpty(payload?.sub) == nil ? "NO" : "YES"
            debugLines.append("  [Gemini oauth_creds] refreshToken: \(refreshStatus), accountId: \(accountIdStatus)")
        } else {
            debugLines.append("  [Gemini oauth_creds] NOT CONFIGURED")
        }

        // 5. Codex native auth (~/.codex/auth.json) - fallback for OpenAI token
        debugLines.append("")
        debugLines.append("Codex Native Auth (~/.codex/auth.json):")
        let codexAuthPath = homeDir.appendingPathComponent(".codex").appendingPathComponent("auth.json")
        if fileManager.fileExists(atPath: codexAuthPath.path) {
            if let codexAuth = readCodexAuth() {
                let hasToken = codexAuth.tokens?.accessToken != nil
                let hasAccountId = codexAuth.tokens?.accountId != nil
                let hasAPIKey = codexAuth.openaiAPIKey != nil
                debugLines.append("  [EXISTS] token: \(hasToken ? "YES" : "NO"), accountId: \(hasAccountId ? "YES" : "NO"), apiKey: \(hasAPIKey ? "YES" : "NO")")
            } else {
                debugLines.append("  [PARSE FAILED]")
            }
        } else {
            debugLines.append("  [NOT FOUND]")
        }

        // 6. codex-lb multi-account auth (~/.codex-lb/store.db + encryption.key)
        debugLines.append("")
        debugLines.append("codex-lb Auth (~/.codex-lb):")
        let codexLBAccounts = readCodexLBOpenAIAccounts()
        if let storePath = lastFoundCodexLBStorePath,
           let keyPath = lastFoundCodexLBKeyPath {
            debugLines.append("  [FOUND] store.db: \(storePath.path)")
            debugLines.append("  [FOUND] encryption.key: \(keyPath.path)")
            debugLines.append("  [ACCOUNTS] \(codexLBAccounts.count) decryptable account(s)")
        } else {
            let candidates = codexLBStorageCandidates()
            if let candidate = candidates.first(where: {
                fileManager.fileExists(atPath: $0.databaseURL.path) || fileManager.fileExists(atPath: $0.keyURL.path)
            }) {
                let dbState = fileManager.fileExists(atPath: candidate.databaseURL.path) ? "FOUND" : "NOT FOUND"
                let keyState = fileManager.fileExists(atPath: candidate.keyURL.path) ? "FOUND" : "NOT FOUND"
                debugLines.append("  [\(dbState)] store.db: \(candidate.databaseURL.path)")
                debugLines.append("  [\(keyState)] encryption.key: \(candidate.keyURL.path)")
                debugLines.append("  [ACCOUNTS] 0 decryptable account(s)")
            } else {
                let defaultStore = homeDir.appendingPathComponent(".codex-lb").appendingPathComponent("store.db")
                let defaultKey = homeDir.appendingPathComponent(".codex-lb").appendingPathComponent("encryption.key")
                debugLines.append("  [NOT FOUND] store.db: \(defaultStore.path)")
                debugLines.append("  [NOT FOUND] encryption.key: \(defaultKey.path)")
            }
        }

        debugLines.append("")
        debugLines.append(contentsOf: authDiscoverySummaryLines())

        debugLines.append(String(repeating: "─", count: 40))

        return debugLines.joined(separator: "\n")
    }

    func logDebugEnvironmentInfo() {
        let fileManager = FileManager.default
        let homeDir = fileManager.homeDirectoryForCurrentUser

        var debugLines: [String] = []
        debugLines.append("========== Environment Debug Info ==========")

        // 1. Report the selected OpenCode credential stores.
        debugLines.append("---------- Auth File Search ----------")
        debugLines.append(contentsOf: openCodeAuthStoreDiagnostics())

        // 2. ~/.local/share/opencode directory contents
        debugLines.append("---------- Directory Contents ----------")
        let opencodeDir = homeDir
            .appendingPathComponent(".local")
            .appendingPathComponent("share")
            .appendingPathComponent("opencode")

        if fileManager.fileExists(atPath: opencodeDir.path) {
            if let contents = try? fileManager.contentsOfDirectory(atPath: opencodeDir.path) {
                let fileCount = contents.filter { !$0.hasPrefix(".") }.count
                debugLines.append("[~/.local/share/opencode] EXISTS")
                debugLines.append("  - Items: \(fileCount)")
                for item in contents.sorted() {
                    var isDir: ObjCBool = false
                    let itemPath = opencodeDir.appendingPathComponent(item).path
                    fileManager.fileExists(atPath: itemPath, isDirectory: &isDir)
                    let typeIndicator = isDir.boolValue ? "[DIR]" : "[FILE]"
                    debugLines.append("    \(typeIndicator) \(item)")
                }
            }
        } else {
            debugLines.append("[~/.local/share/opencode] NOT FOUND")
        }

        // 3. ~/Library/Application Support/opencode directory (macOS fallback)
        let macOSDir = homeDir
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("opencode")

        if fileManager.fileExists(atPath: macOSDir.path) {
            if let contents = try? fileManager.contentsOfDirectory(atPath: macOSDir.path) {
                let fileCount = contents.filter { !$0.hasPrefix(".") }.count
                debugLines.append("[~/Library/Application Support/opencode] EXISTS")
                debugLines.append("  - Items: \(fileCount)")
                for item in contents.sorted() {
                    var isDir: ObjCBool = false
                    let itemPath = macOSDir.appendingPathComponent(item).path
                    fileManager.fileExists(atPath: itemPath, isDirectory: &isDir)
                    let typeIndicator = isDir.boolValue ? "[DIR]" : "[FILE]"
                    debugLines.append("    \(typeIndicator) \(item)")
                }
            }
        } else {
            debugLines.append("[~/Library/Application Support/opencode] NOT FOUND")
        }

        // 4. ~/.config/opencode directory (antigravity-accounts.json)
        let configDir = homeDir
            .appendingPathComponent(".config")
            .appendingPathComponent("opencode")

        if fileManager.fileExists(atPath: configDir.path) {
            if let contents = try? fileManager.contentsOfDirectory(atPath: configDir.path) {
                let fileCount = contents.filter { !$0.hasPrefix(".") }.count
                debugLines.append("[~/.config/opencode] EXISTS")
                debugLines.append("  - Items: \(fileCount)")
                for item in contents.sorted() {
                    var isDir: ObjCBool = false
                    let itemPath = configDir.appendingPathComponent(item).path
                    fileManager.fileExists(atPath: itemPath, isDirectory: &isDir)
                    let typeIndicator = isDir.boolValue ? "[DIR]" : "[FILE]"
                    debugLines.append("    \(typeIndicator) \(item)")
                }
            }
        } else {
            debugLines.append("[~/.config/opencode] NOT FOUND")
        }

        // 4. OpenCode CLI existence
        let opencodeCLI = homeDir.appendingPathComponent(".opencode/bin/opencode")
        if fileManager.fileExists(atPath: opencodeCLI.path) {
            debugLines.append("[OpenCode CLI] EXISTS at \(opencodeCLI.path)")
        } else {
            debugLines.append("[OpenCode CLI] NOT FOUND at \(opencodeCLI.path)")
        }

        debugLines.append(contentsOf: authDiscoverySummaryLines())

        // 5. Token existence and lengths (masked for security)
        debugLines.append("---------- Token Status ----------")

        if let auth = readOpenCodeAuth() {
            // Anthropic (Claude)
            if let anthropic = auth.anthropic {
                debugLines.append("[Anthropic] OAuth Present")
                debugLines.append("  - Access Token: \(anthropic.access.count) chars")
                debugLines.append("  - Refresh Token: \(anthropic.refresh.count) chars")
                debugLines.append("  - Account ID: \(anthropic.accountId ?? "nil")")
                let expiresDate = Date(timeIntervalSince1970: TimeInterval(anthropic.expires))
                let isExpired = expiresDate < Date()
                debugLines.append("  - Expires: \(expiresDate) (\(isExpired ? "EXPIRED" : "valid"))")
            } else {
                debugLines.append("[Anthropic] NOT CONFIGURED")
            }

            // OpenAI
            if let openai = auth.openai {
                let metadata = resolvedOpenAIAuthMetadata(from: openai)
                debugLines.append("[OpenAI] OAuth Present")
                debugLines.append("  - Access Token: \(openai.access.count) chars")
                debugLines.append("  - Refresh Token: \(openai.refresh.count) chars")
                let expiresDate = Date(timeIntervalSince1970: TimeInterval(openai.expires))
                let isExpired = expiresDate < Date()
                debugLines.append("  - Expires: \(expiresDate) (\(isExpired ? "EXPIRED" : "valid"))")
                debugLines.append("  - Account ID: \(metadata.accountId ?? "nil")")
                if let overrideAccountId = metadata.overrideAccountId,
                   overrideAccountId != metadata.accountId {
                    debugLines.append("  - Account Override: \(overrideAccountId)")
                }
                debugLines.append("  - Email: \(metadata.email ?? "nil")")
            } else if let openaiAPIKey = auth.openaiAPIKey {
                debugLines.append("[OpenAI] API Key Present")
                debugLines.append("  - Key Length: \(openaiAPIKey.key.count) chars")
                debugLines.append("  - Key Preview: \(maskToken(openaiAPIKey.key))")
            } else {
                debugLines.append("[OpenAI] NOT CONFIGURED")
            }

            // GitHub Copilot
            let discoveredCopilotAccounts = getGitHubCopilotAccounts()
            let copilotStatusLine = gitHubCopilotTokenStatusLine().trimmingCharacters(in: .whitespaces)
            debugLines.append(copilotStatusLine)
            if !discoveredCopilotAccounts.isEmpty {
                for account in discoveredCopilotAccounts {
                    let accountLabel =
                        account.login?.nilIfEmpty
                        ?? account.accountId?.nilIfEmpty
                        ?? "unknown"
                    debugLines.append("  - Account: \(accountLabel)")
                    debugLines.append("  - Source: \(account.source.description)")
                }
            }

            // OpenRouter
            if let openrouter = auth.openrouter {
                debugLines.append("[OpenRouter] API Key Present")
                debugLines.append("  - Key Length: \(openrouter.key.count) chars")
                debugLines.append("  - Key Preview: \(maskToken(openrouter.key))")
            } else {
                debugLines.append("[OpenRouter] NOT CONFIGURED")
            }

            // OpenCode
            if let opencode = auth.opencode {
                debugLines.append("[OpenCode] API Key Present")
                debugLines.append("  - Key Length: \(opencode.key.count) chars")
                debugLines.append("  - Key Preview: \(maskToken(opencode.key))")
            } else {
                debugLines.append("[OpenCode] NOT CONFIGURED")
            }

            if let openCodeGo = auth.openCodeGo {
                debugLines.append("[OpenCode Go] API Key Present")
                debugLines.append("  - Key Length: \(openCodeGo.key.count) chars")
                debugLines.append("  - Key Preview: \(maskToken(openCodeGo.key))")
            } else {
                debugLines.append("[OpenCode Go] NOT CONFIGURED")
            }

            // Kimi for Coding
            if let kimi = auth.kimiForCoding {
                debugLines.append("[Kimi for Coding] API Key Present")
                debugLines.append("  - Key Length: \(kimi.key.count) chars")
                debugLines.append("  - Key Preview: \(maskToken(kimi.key))")
            } else {
                debugLines.append("[Kimi for Coding] NOT CONFIGURED")
            }

            if let minimaxCodingPlan = auth.minimaxCodingPlan {
                debugLines.append("[MiniMax Coding Plan] API Key Present")
                debugLines.append("  - Key Length: \(minimaxCodingPlan.key.count) chars")
                debugLines.append("  - Key Preview: \(maskToken(minimaxCodingPlan.key))")
            } else {
                debugLines.append("[MiniMax Coding Plan] NOT CONFIGURED")
            }

            if let zaiCodingPlan = auth.zaiCodingPlan {
                debugLines.append("[Z.AI Coding Plan] API Key Present")
                debugLines.append("  - Key Length: \(zaiCodingPlan.key.count) chars")
                debugLines.append("  - Key Preview: \(maskToken(zaiCodingPlan.key))")
            } else {
                debugLines.append("[Z.AI Coding Plan] NOT CONFIGURED")
            }

            if let nanoGpt = auth.nanoGpt {
                debugLines.append("[Nano-GPT] API Key Present")
                debugLines.append("  - Key Length: \(nanoGpt.key.count) chars")
                debugLines.append("  - Key Preview: \(maskToken(nanoGpt.key))")
            } else {
                debugLines.append("[Nano-GPT] NOT CONFIGURED")
            }
        } else {
            debugLines.append("[OpenCode credentials] PARSE FAILED or NOT FOUND")
        }

        // 6. Antigravity accounts
        if let accounts = readAntigravityAccounts() {
            debugLines.append("[Antigravity Accounts] \(accounts.accounts.count) account(s)")
            debugLines.append("  - Active Index: \(accounts.activeIndex.map { String($0) } ?? "n/a")")
            for (index, account) in accounts.accounts.enumerated() {
                let activeMarker = index == accounts.activeIndex ? " (ACTIVE)" : ""
                debugLines.append("  - [\(index)] \(account.email ?? "unknown")\(activeMarker)")
                debugLines.append("    - Enabled: \(account.enabled == false ? "NO" : "YES")")
                debugLines.append("    - Refresh Token: \(account.refreshToken?.count ?? 0) chars")
                debugLines.append("    - Project ID: \(account.projectId ?? account.managedProjectId ?? "missing")")
            }
        } else {
            debugLines.append("[Antigravity Accounts] NOT FOUND or PARSE FAILED")
        }

        if let geminiOAuthCreds = readGeminiOAuthCreds() {
            debugLines.append("[Gemini oauth_creds] FOUND at \(lastFoundGeminiOAuthCredsPath?.path ?? geminiOAuthCredsPath().path)")
            debugLines.append("  - Refresh Token: \(normalizedNonEmpty(geminiOAuthCreds.refreshToken) != nil ? "YES" : "NO")")
            let payload = decodeGeminiIDTokenPayload(geminiOAuthCreds.idToken)
            debugLines.append("  - Account ID: \(normalizedNonEmpty(payload?.sub) ?? "nil")")
            debugLines.append("  - Email: \(normalizedNonEmpty(payload?.email) ?? "nil")")
        } else {
            debugLines.append("[Gemini oauth_creds] NOT FOUND or PARSE FAILED")
        }

        // 7. Codex native auth (~/.codex/auth.json)
        debugLines.append("---------- Codex Native Auth ----------")
        let codexAuthPath = homeDir.appendingPathComponent(".codex").appendingPathComponent("auth.json")
        if fileManager.fileExists(atPath: codexAuthPath.path) {
            if let codexAuth = readCodexAuth() {
                debugLines.append("[Codex Auth] EXISTS at \(codexAuthPath.path)")
                if let tokens = codexAuth.tokens {
                    debugLines.append("  - Access Token: \(tokens.accessToken != nil ? "\(tokens.accessToken!.count) chars" : "nil")")
                    debugLines.append("  - Account ID: \(tokens.accountId ?? "nil")")
                    debugLines.append("  - Refresh Token: \(tokens.refreshToken != nil ? "\(tokens.refreshToken!.count) chars" : "nil")")
                } else {
                    debugLines.append("  - Tokens: nil")
                }
                debugLines.append("  - OPENAI_API_KEY: \(codexAuth.openaiAPIKey != nil ? "SET" : "nil")")
                debugLines.append("  - Last Refresh: \(codexAuth.lastRefresh ?? "nil")")
            } else {
                debugLines.append("[Codex Auth] PARSE FAILED at \(codexAuthPath.path)")
            }
        } else {
            debugLines.append("[Codex Auth] NOT FOUND at \(codexAuthPath.path)")
        }

        // 8. oc-chatgpt-multi-auth (~/.opencode/*.json)
        debugLines.append("---------- oc-chatgpt-multi-auth ----------")
        let openCodeMultiAuthPaths = openCodeMultiAuthPaths()
        let openCodeMultiAuthAccounts = readOpenAIMultiAuthFiles()
        let existingOpenCodeMultiAuthPaths = openCodeMultiAuthPaths.filter { fileManager.fileExists(atPath: $0.path) }
        if existingOpenCodeMultiAuthPaths.isEmpty {
            debugLines.append("[oc-chatgpt-multi-auth] auth/openai.json: NOT FOUND")
            debugLines.append("[oc-chatgpt-multi-auth] openai-codex-accounts.json: NOT FOUND")
        } else {
            for path in existingOpenCodeMultiAuthPaths {
                let accountCount = readOpenAIMultiAuthFiles(at: [path]).count
                debugLines.append("[oc-chatgpt-multi-auth] \(path.path): \(accountCount) account(s)")
            }
            debugLines.append("[oc-chatgpt-multi-auth] Total parsed accounts: \(openCodeMultiAuthAccounts.count)")
        }

        // 9. codex-lb auth (~/.codex-lb/store.db + encryption.key)
        debugLines.append("---------- codex-lb Auth ----------")
        let codexLBAccounts = readCodexLBOpenAIAccounts()
        if let storePath = lastFoundCodexLBStorePath,
           let keyPath = lastFoundCodexLBKeyPath {
            debugLines.append("[codex-lb] store.db: \(storePath.path)")
            debugLines.append("[codex-lb] encryption.key: \(keyPath.path)")
            debugLines.append("[codex-lb] Accounts: \(codexLBAccounts.count) decryptable")
        } else {
            let candidates = codexLBStorageCandidates()
            if let candidate = candidates.first(where: {
                fileManager.fileExists(atPath: $0.databaseURL.path) || fileManager.fileExists(atPath: $0.keyURL.path)
            }) {
                let dbState = fileManager.fileExists(atPath: candidate.databaseURL.path) ? "FOUND" : "NOT FOUND"
                let keyState = fileManager.fileExists(atPath: candidate.keyURL.path) ? "FOUND" : "NOT FOUND"
                debugLines.append("[codex-lb] store.db: \(candidate.databaseURL.path) (\(dbState))")
                debugLines.append("[codex-lb] encryption.key: \(candidate.keyURL.path) (\(keyState))")
                debugLines.append("[codex-lb] Accounts: 0 decryptable")
            } else {
                debugLines.append("[codex-lb] store.db: NOT FOUND")
                debugLines.append("[codex-lb] encryption.key: NOT FOUND")
            }
        }

        debugLines.append("================================================")

        // Log all debug info
        let fullDebugLog = debugLines.joined(separator: "\n")
        logger.info("\n\(fullDebugLog)")

        // Also write to debug file for easier access
        #if DEBUG
        writeToDebugFile(fullDebugLog)
        #endif
    }

    /// Masks a token for secure logging (shows first 4 and last 4 chars)
    private func maskToken(_ token: String) -> String {
        guard token.count > 8 else { return "***" }
        let prefix = String(token.prefix(4))
        let suffix = String(token.suffix(4))
        return "\(prefix)...\(suffix)"
    }

    /// Writes debug info to file for easier access
    private func writeToDebugFile(_ content: String) {
        let path = "/tmp/provider_debug.log"
        let timestampedContent = "[\(Date())] TokenManager Environment Info:\n\(content)\n\n"
        if let data = timestampedContent.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: path) {
                if let handle = FileHandle(forWritingAtPath: path) {
                    handle.seekToEndOfFile()
                    handle.write(data)
                    handle.closeFile()
                }
            } else {
                try? data.write(to: URL(fileURLWithPath: path))
            }
        }
    }

}
