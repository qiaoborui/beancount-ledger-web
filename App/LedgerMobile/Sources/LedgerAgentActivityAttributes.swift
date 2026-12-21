import Foundation

#if os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
#endif

/// The Live Activity of one Pilot turn that runs while the app is away.
/// Mac Catalyst has no Live Activities, but the background run still words
/// its endings with `ContentState.Phase`.
struct LedgerAgentActivityAttributes: Codable, Hashable {
    struct ContentState: Codable, Hashable, Sendable {
        enum Phase: String, Codable, Hashable, Sendable {
            case running, answered, review, failed, interrupted
        }
        let phase: Phase
        /// The current step while running, then a line about the result.
        /// Generic when the ledger is privacy protected.
        let detail: String
        let steps: Int
    }

    let startedAt: Date
}

#if os(iOS) && !targetEnvironment(macCatalyst)
extension LedgerAgentActivityAttributes: ActivityAttributes {}
#endif
