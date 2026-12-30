import Foundation

/// A file size the way a person reads it: 640 B, 2.4 KB.
enum LedgerAgentBytes {
    static func text(_ count: Int) -> String {
        count < 1000 ? "\(count) B" : String(format: "%.1f KB", Double(count) / 1000)
    }
}
