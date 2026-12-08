#if os(iOS)
import CryptoKit
import DeviceCheck
import Foundation

/// App Attest for the 内置 service's free tier: once per install, a key only
/// this App on a real device can hold is attested to the relay, which answers
/// with a grant kept in the keychain. The grant then travels in every
/// credential, so the free allowance follows that key rather than a device id
/// anyone could invent (`docs/ai-relay.md`). Where App Attest is unavailable
/// (the simulator, some devices) or the relay has it off, nothing happens and
/// the device id is used as before.
@MainActor
final class LedgerBuiltinAttestation {
    static let shared = LedgerBuiltinAttestation()

    private let store = LedgerKeychainKeyStore(service: LedgerAgentSettings.keychainService, account: "builtin-attest-grant")
    private var cached: String??
    private var running = false

    var grant: String? {
        if let cached { return cached }
        let value = (try? store.load()) ?? nil
        cached = .some(value)
        return value
    }

    /// Attests a new key and keeps the grant, unless there is one already.
    /// Failures are silent: the next time the App comes to the front, or the
    /// allowance is read, tries again.
    func prepare(session: URLSession = .shared) async {
        guard grant == nil, !running, DCAppAttestService.shared.isSupported,
              let relay = LedgerBuiltinModel.relayURL else { return }
        running = true
        defer { running = false }
        do {
            let challenge = try await Self.challenge(relay: relay, session: session)
            let service = DCAppAttestService.shared
            let keyID = try await service.generateKey()
            let hash = Data(SHA256.hash(data: Data(challenge.utf8)))
            let object = try await service.attestKey(keyID, clientDataHash: hash)
            let grant = try await Self.exchange(relay: relay, keyID: keyID, object: object, challenge: challenge, session: session)
            try store.save(grant)
            cached = .some(grant)
        } catch {
            LedgerCrashLog.shared.record("内置模型设备验证跳过")
        }
    }

    private static func challenge(relay: String, session: URLSession) async throws -> String {
        guard let url = URL(string: relay + "/attest/challenge") else { throw URLError(.badURL) }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let challenge = body["challenge"] as? String else { throw URLError(.badServerResponse) }
        return challenge
    }

    private static func exchange(relay: String, keyID: String, object: Data, challenge: String,
                                 session: URLSession) async throws -> String {
        guard let url = URL(string: relay + "/session") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "deviceId": LedgerBuiltinModel.deviceID(),
            "attestation": ["keyId": keyID, "object": object.base64EncodedString(), "challenge": challenge],
        ])
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let grant = body["grant"] as? String, !grant.isEmpty else { throw URLError(.badServerResponse) }
        return grant
    }
}
#endif
