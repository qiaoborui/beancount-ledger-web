import Foundation
import StoreKit

/// What `LedgerAssistantStore` needs around StoreKit and that can be tested
/// without it: a wait that ends, the words and codes for a failure, the rule
/// for a renewal that is late, and the record 设置 → 诊断 shows.

/// Waits for `work` at most `limit`; nil when it took longer. A task group
/// would wait for the slow side too, and StoreKit's calls are not known to
/// stop when they are cancelled, so the late one is left to end by itself.
func ledgerAnswer<Value: Sendable>(within limit: Duration, _ work: @escaping @Sendable () async -> Value) async -> Value? {
    let (answers, continuation) = AsyncStream<Value?>.makeStream()
    let working = Task {
        continuation.yield(await work())
        continuation.finish()
    }
    let timing = Task {
        try? await Task.sleep(for: limit)
        continuation.yield(nil)
        continuation.finish()
    }
    defer {
        working.cancel()
        timing.cancel()
    }
    for await answer in answers { return answer }
    return nil
}

/// A subscription's period can end before the transaction of the next one
/// arrives (in TestFlight, where every subscription renews daily, that is each
/// day). StoreKit's renewal state tells that gap from an end.
enum LedgerSubscriptionGap {
    /// How long a renewal that is on may be late.
    static let slack: TimeInterval = 3600

    /// Until when an ended period still counts, or nil when it is over.
    static func until(ended: Date, subscribed: Bool, graceEnds: Date?, willRenew: Bool, now: Date) -> Date? {
        if let graceEnds, graceEnds > now { return graceEnds }
        if subscribed { return now.addingTimeInterval(slack) }
        let end = ended.addingTimeInterval(slack)
        return willRenew && end > now ? end : nil
    }
}

/// A StoreKit error as the user reads it, and as the record keeps it.
enum LedgerPurchaseFailure {
    /// nil when the user called it off, which needs no message.
    static func message(for error: Error) -> String? {
        let code = codes(of: error).first ?? ""
        if let error = error as? StoreKitError {
            switch error {
            case .userCancelled: return nil
            case .networkError: return String(localized: "连不上 App Store，请检查网络后重试。（\(code)）")
            case .notAvailableInStorefront: return String(localized: "这个商品在你的 App Store 地区还不能购买。")
            case .notEntitled: return String(localized: "这个安装包不支持内购，请使用 App Store 或 TestFlight 的版本。")
            default: break
            }
        }
        if let error = error as? Product.PurchaseError {
            switch error {
            case .productUnavailable: return String(localized: "App Store 暂时不提供这个商品，请稍后重试。")
            case .purchaseNotAllowed: return String(localized: "这台设备不允许购买，请检查「屏幕使用时间」里的限制。")
            default: break
            }
        }
        return String(localized: "App Store 没有完成这次操作，请稍后重试。（\(code)）")
    }

    /// The error and what caused it, outermost first: domains and codes only,
    /// since the rest of an error can name the account.
    static func codes(of error: Error) -> [String] {
        var next: NSError? = error as NSError
        if let error = error as? StoreKitError {
            switch error {
            case let .networkError(cause): next = cause as NSError
            case let .systemError(cause): next = cause as NSError
            default: break
            }
        }
        var codes: [String] = []
        while let error = next, codes.count < 5 {
            codes.append("\(error.domain) \(error.code)")
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return codes
    }
}

/// The last purchases, restores and changes of what is owned, one line each,
/// so a failure in TestFlight can be read afterwards in 设置 → 诊断. A line
/// holds the time, the versions, the product and error codes; never an Apple
/// Account, a price or a transaction. It stays on the device.
@MainActor
struct LedgerPurchaseLog {
    nonisolated static let fileName = "purchases.log"
    nonisolated static let maximumLines = 100

    var url: URL = LedgerCrashLog.defaultDirectory().appendingPathComponent(LedgerPurchaseLog.fileName)
    var now: () -> Date = { Date() }

    func record(_ event: String) {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let app = LedgerCrashLog.bundleVersion()
        let line = [LedgerCrashLog.isoTimestamp(now()), "\(app.version) (\(app.build))",
                    "iOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
                    event.replacingOccurrences(of: "\n", with: " ")].joined(separator: " · ")
        let lines = (text().map { $0.split(separator: "\n").map(String.init) } ?? []) + [line]
        LedgerCrashLog.prepareDirectory(url.deletingLastPathComponent())
        try? Data((lines.suffix(Self.maximumLines).joined(separator: "\n") + "\n").utf8).write(to: url, options: .atomic)
    }

    /// The lines, oldest first; nil when nothing was recorded.
    func text() -> String? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
