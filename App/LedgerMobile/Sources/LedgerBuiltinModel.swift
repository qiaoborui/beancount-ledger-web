import Foundation

/// The App's 内置 model provider: DeepSeek through the App's own relay
/// (`server/cmd/ledger-ai-relay`, `docs/ai-relay.md`), so a user needs no API
/// key. The relay address comes from the build (`LedgerAIRelayURL` in
/// Info.plist, from the `LEDGER_AI_RELAY_URL` build setting); a build without
/// one does not offer the provider.
///
/// The "key" a turn sends for this provider is a credential, not a secret:
/// the relay address, this install's device id and the current subscription
/// transaction's JWS. The native core trades it for a short-lived relay token.
enum LedgerBuiltinModel {
    static let provider = "builtin"
    static let preferredModel = "deepseek-flash"

    /// The relay's base URL ending in /v1, or nil when the build has none.
    static let relayURL: String? = {
        #if DEBUG
        // Local tests point a debug build at a relay on this Mac.
        if let test = ProcessInfo.processInfo.environment["LEDGER_TEST_AI_RELAY_URL"], !test.isEmpty {
            return relayURL(from: test, allowLoopbackHTTP: true)
        }
        #endif
        return relayURL(from: Bundle.main.object(forInfoDictionaryKey: "LedgerAIRelayURL") as? String)
    }()

    static func relayURL(from raw: String?, allowLoopbackHTTP: Bool = false) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty,
              url.user == nil, url.query == nil else { return nil }
        let loopback = host == "localhost" || host == "127.0.0.1" || host == "::1"
        guard scheme == "https" || (scheme == "http" && allowLoopbackHTTP && loopback) else { return nil }
        while text.hasSuffix("/") { text.removeLast() }
        return text.hasSuffix("/v1") ? text : text + "/v1"
    }

    static var isAvailable: Bool { relayURL != nil }

    /// The JWS of the current subscription transaction, which the App's
    /// purchase store keeps; nil on the free tier. Set once at launch.
    @MainActor static var currentTransaction: () -> String? = { nil }
    /// The grant an App Attest key earned from the relay, which keys the free
    /// tier by that key; nil before attestation or where it is unavailable.
    /// Set once at launch.
    @MainActor static var currentGrant: () -> String? = { nil }

    /// The credential a turn sends as its API key.
    @MainActor static func credential(deviceID: String = LedgerBuiltinModel.deviceID()) -> String? {
        guard let relayURL else { return nil }
        return credential(relay: relayURL, deviceID: deviceID, signedTransaction: currentTransaction(), grant: currentGrant())
    }

    static func credential(relay: String, deviceID: String, signedTransaction: String?, grant: String? = nil) -> String {
        var fields = ["relay": relay, "deviceId": deviceID]
        if let signedTransaction, !signedTransaction.isEmpty { fields["signedTransaction"] = signedTransaction }
        if let grant, !grant.isEmpty { fields["grant"] = grant }
        let data = (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private static let deviceStore = LedgerKeychainKeyStore(service: LedgerAgentSettings.keychainService, account: "builtin-device-id")
    @MainActor private static var cachedDeviceID: String?
    /// What `deviceID()` hands out while the keychain cannot answer. Never
    /// saved; the keychain is read again on the next call.
    @MainActor private static var throwawayDeviceID: String?

    /// A random id for this install, kept in the keychain so the free tier's
    /// allowance follows the device rather than each launch. It identifies
    /// nothing about the user.
    @MainActor static func deviceID() -> String {
        if let cachedDeviceID { return cachedDeviceID }
        let saved: String?
        do { saved = try deviceStore.load() } catch {
            // A keychain that cannot answer (locked) does not mean there is no
            // id: a fresh one saved over it would reset this install's
            // allowance. Use a throwaway for now and read again next time. The
            // throwaway is the same for the rest of this run, so a purchase
            // and the request after it name the same device.
            if let throwawayDeviceID { return throwawayDeviceID }
            let throwaway = UUID().uuidString.lowercased()
            throwawayDeviceID = throwaway
            return throwaway
        }
        let id = saved ?? {
            let fresh = UUID().uuidString.lowercased()
            try? deviceStore.save(fresh)
            return fresh
        }()
        cachedDeviceID = id
        return id
    }
}

/// What the relay says about this install's allowance (`/v1/session`).
struct LedgerBuiltinAllowance: Decodable, Equatable, Sendable {
    var tier: String
    var limitUSD: Double
    var spentUSD: Double
    var resetsAt: Date

    var isPro: Bool { tier == "pro" }
    /// The share of this month's allowance left, 0…1.
    var remaining: Double { limitUSD > 0 ? max(0, 1 - spentUSD / limitUSD) : 0 }

    /// Asks the relay for the allowance of the credential's subject.
    static func fetch(credential: String, session: URLSession = .shared) async throws -> LedgerBuiltinAllowance {
        guard let data = credential.data(using: .utf8),
              let fields = try JSONSerialization.jsonObject(with: data) as? [String: String],
              let relay = fields["relay"], let url = URL(string: relay + "/session") else {
            throw LedgerAgentError.notConfigured
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "deviceId": fields["deviceId"] ?? "", "signedTransaction": fields["signedTransaction"] ?? "",
            "grant": fields["grant"] ?? "",
        ])
        let (body, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw LedgerAgentError.failed(String(localized: "内置模型服务暂时连不上"))
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: text))
        }
        return try decoder.decode(LedgerBuiltinAllowance.self, from: body)
    }
}
