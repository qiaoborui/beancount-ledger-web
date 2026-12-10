import Foundation
import Security
import XCTest
@testable import LedgerMobile

final class LedgerBuiltinModelTests: XCTestCase {
    func testRelayURLIsHTTPSEndingInV1() {
        XCTAssertEqual(LedgerBuiltinModel.relayURL(from: "https://relay.example.com"), "https://relay.example.com/v1")
        XCTAssertEqual(LedgerBuiltinModel.relayURL(from: " https://relay.example.com/v1/ "), "https://relay.example.com/v1")
        XCTAssertNil(LedgerBuiltinModel.relayURL(from: ""))
        XCTAssertNil(LedgerBuiltinModel.relayURL(from: nil))
        XCTAssertNil(LedgerBuiltinModel.relayURL(from: "http://relay.example.com"))
        XCTAssertNil(LedgerBuiltinModel.relayURL(from: "https://u:p@relay.example.com"))
        XCTAssertNil(LedgerBuiltinModel.relayURL(from: "https://relay.example.com?x=1"))
    }

    func testLoopbackHTTPOnlyWhenAllowed() {
        XCTAssertNil(LedgerBuiltinModel.relayURL(from: "http://127.0.0.1:8080"))
        XCTAssertEqual(LedgerBuiltinModel.relayURL(from: "http://127.0.0.1:8080", allowLoopbackHTTP: true), "http://127.0.0.1:8080/v1")
        XCTAssertNil(LedgerBuiltinModel.relayURL(from: "http://relay.example.com", allowLoopbackHTTP: true))
    }

    func testCredentialCarriesTheSubscriptionOnlyWhenThereIsOne() throws {
        let free = LedgerBuiltinModel.credential(relay: "https://r/v1", deviceID: "d", signedTransaction: nil)
        XCTAssertEqual(try decode(free), ["relay": "https://r/v1", "deviceId": "d"])
        let paid = LedgerBuiltinModel.credential(relay: "https://r/v1", deviceID: "d", signedTransaction: "a.b.c")
        XCTAssertEqual(try decode(paid), ["relay": "https://r/v1", "deviceId": "d", "signedTransaction": "a.b.c"])
        let attested = LedgerBuiltinModel.credential(relay: "https://r/v1", deviceID: "d", signedTransaction: nil, grant: "g")
        XCTAssertEqual(try decode(attested), ["relay": "https://r/v1", "deviceId": "d", "grant": "g"])
        // The native core tells a credential from a bare token by its brace.
        XCTAssertTrue(paid.hasPrefix("{"))
    }

    func testAllowanceDecodesTheRelayAnswer() throws {
        let json = #"{"token":"t","expiresAt":"2026-12-04T00:22:13.186998+08:00","tier":"pro","limitUSD":3,"spentUSD":0.75,"resetsAt":"2027-01-01T00:00:00Z"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let allowance = try decoder.decode(LedgerBuiltinAllowance.self, from: Data(json.utf8))
        XCTAssertTrue(allowance.isPro)
        XCTAssertEqual(allowance.remaining, 0.75, accuracy: 0.0001)
    }

    @MainActor
    func testDefaultChoicePrefersTheBuiltInServiceWhenOffered() {
        let catalog = LedgerAgentCatalog(providers: [
            .init(id: "anthropic", title: "Anthropic", models: [.init(id: "claude-sonnet-4-5", title: "Sonnet")]),
            .init(id: "builtin", title: "内置", models: [.init(id: "deepseek-v4-pro", title: "Pro"), .init(id: "deepseek-flash", title: "Flash")]),
        ])
        XCTAssertEqual(LedgerAgentSettings.defaultChoice(in: catalog), .init(provider: "builtin", model: "deepseek-flash"))
        let without = LedgerAgentCatalog(providers: [catalog.providers[0]])
        XCTAssertEqual(LedgerAgentSettings.defaultChoice(in: without).provider, "anthropic")
    }

    @MainActor
    func testConsentIsAskedPerRecipientAndCanBeWithdrawn() throws {
        let suite = "LedgerBuiltinModelTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let keys: (String) -> LedgerKeychainKeyStore = { .init(service: suite, account: $0) }
        let catalog = LedgerAgentCatalog(providers: [
            .init(id: "anthropic", title: "Anthropic", models: [.init(id: "claude-sonnet-4-5", title: "Sonnet")]),
            .init(id: "openai", title: "OpenAI", models: [.init(id: "gpt-5-mini", title: "mini")]),
        ])
        let settings = LedgerAgentSettings(defaults: defaults, catalog: catalog, keyStore: keys)
        XCTAssertFalse(settings.hasAIConsent)
        settings.grantAIConsent()
        XCTAssertTrue(settings.hasAIConsent)
        XCTAssertTrue(LedgerAgentSettings(defaults: defaults, catalog: catalog, keyStore: keys).hasAIConsent, "consent is kept")
        // Another recipient asks again; going back does not.
        settings.select(provider: "openai")
        XCTAssertFalse(settings.hasAIConsent)
        XCTAssertEqual(settings.consentRecipient, "OpenAI")
        settings.select(provider: "anthropic")
        XCTAssertTrue(settings.hasAIConsent)
        settings.revokeAIConsent()
        XCTAssertFalse(settings.hasAIConsent)
        XCTAssertFalse(settings.isReady)
    }

    func testKeychainStoreTellsALockedKeychainFromAMissingKey() throws {
        let store = LedgerKeychainKeyStore(service: "LedgerKeychainTests-" + UUID().uuidString, account: "api-key")
        addTeardownBlock { try? store.remove() }
        let missing = try skippingWithoutKeychain { try store.load() }
        XCTAssertNil(missing, "an item that was never saved is nil, not an error")
        try skippingWithoutKeychain { try store.save("sk-test") }
        XCTAssertEqual(try skippingWithoutKeychain { try store.load() }, "sk-test")
    }

    /// Runs a keychain call, or skips the test where the host has no usable
    /// keychain: unit tests are built without code signing (no entitlement,
    /// -34018), and a CI machine's keychain is locked (-25308).
    private func skippingWithoutKeychain<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as NSError where error.domain == "LedgerKeychainKeyStore"
            && [errSecMissingEntitlement, errSecInteractionNotAllowed, errSecNotAvailable, errSecNoDefaultKeychain]
                .contains(OSStatus(error.code)) {
            throw XCTSkip("the test host has no usable keychain (\(error.code))")
        }
    }

    func testOnlyATemporarilyUnavailableKeychainIsWorthReadingAgain() {
        let locked = NSError(domain: "LedgerKeychainKeyStore", code: Int(errSecInteractionNotAllowed))
        XCTAssertTrue(LedgerKeychainKeyStore.isTemporarilyUnavailable(locked))
        XCTAssertFalse(LedgerKeychainKeyStore.isTemporarilyUnavailable(NSError(domain: "LedgerKeychainKeyStore", code: Int(errSecDuplicateItem))))
        XCTAssertFalse(LedgerKeychainKeyStore.isTemporarilyUnavailable(NSError(domain: NSCocoaErrorDomain, code: Int(errSecInteractionNotAllowed))))
    }

    private func decode(_ credential: String) throws -> [String: String] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(credential.utf8)) as? [String: String])
    }
}
