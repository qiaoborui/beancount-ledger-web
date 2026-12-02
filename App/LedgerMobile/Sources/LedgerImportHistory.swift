import Foundation

enum LedgerImportFreshness: Int, Equatable, Sendable {
    case overdue
    case attention
    case current
    case missing
    /// Archived bills of a channel the registry no longer offers.
    case removed

    var title: String {
        switch self {
        case .overdue: String(localized: "需要更新")
        case .attention: String(localized: "建议更新")
        case .current: String(localized: "已更新")
        case .missing: String(localized: "暂无记录")
        case .removed: String(localized: "渠道已移除")
        }
    }
}

struct LedgerImportChannelStatus: Identifiable, Equatable, Sendable {
    let provider: LedgerImportChannel
    let document: LedgerImportDocument?
    let freshness: LedgerImportFreshness
    let daysSinceCoverage: Int?

    var id: String { provider.id }
}

enum LedgerImportHistory {
    /// The newest archived bill per channel, for every channel a bill names:
    /// a channel the registry no longer offers is kept, not dropped.
    static func latestDocumentsByProvider(
        _ documents: [LedgerImportDocument],
        registry: LedgerImportChannelRegistry = .current
    ) -> [String: LedgerImportDocument] {
        var latest: [String: LedgerImportDocument] = [:]
        for document in documents {
            guard let provider = registry.providerID(of: document) else { continue }
            if let current = latest[provider], !isLater(document, than: current) { continue }
            latest[provider] = document
        }
        return latest
    }

    /// Every open channel, plus each removed channel that still has archived
    /// bills (shown as 渠道已移除 with the generic icon).
    static func channelStatuses(
        documents: [LedgerImportDocument],
        registry: LedgerImportChannelRegistry = .current,
        referenceDate: Date = Date()
    ) -> [LedgerImportChannelStatus] {
        let latest = latestDocumentsByProvider(documents, registry: registry)
        let removed = latest.keys.filter { registry.enabledChannel($0) == nil }.sorted().map(registry.display)
        return (registry.enabledChannels + removed).map { provider in
            guard provider.enabled else {
                return LedgerImportChannelStatus(provider: provider, document: latest[provider.id],
                                                 freshness: .removed, daysSinceCoverage: nil)
            }
            guard let document = latest[provider.id],
                  let coverage = coverageDate(document),
                  let date = dayDate(coverage) else {
                return LedgerImportChannelStatus(
                    provider: provider,
                    document: latest[provider.id],
                    freshness: .missing,
                    daysSinceCoverage: nil
                )
            }
            let days = max(0, calendar.dateComponents([.day], from: date, to: referenceDate).day ?? 0)
            let freshness: LedgerImportFreshness
            if days > 35 {
                freshness = .overdue
            } else if days > 20 {
                freshness = .attention
            } else {
                freshness = .current
            }
            return LedgerImportChannelStatus(
                provider: provider,
                document: document,
                freshness: freshness,
                daysSinceCoverage: days
            )
        }
        .sorted {
            if $0.freshness.rawValue != $1.freshness.rawValue {
                return $0.freshness.rawValue < $1.freshness.rawValue
            }
            return $0.provider.label.localizedStandardCompare($1.provider.label) == .orderedAscending
        }
    }

    static func sortedDocuments(_ documents: [LedgerImportDocument]) -> [LedgerImportDocument] {
        documents.sorted {
            if $0.modTime != $1.modTime { return $0.modTime > $1.modTime }
            return $0.id > $1.id
        }
    }

    static func coverageDate(_ document: LedgerImportDocument) -> String? {
        document.dateEnd ?? document.dateStart
    }

    static func coverageText(_ document: LedgerImportDocument) -> String {
        if let start = document.dateStart, let end = document.dateEnd, start != end {
            return String(localized: "覆盖 \(slashDate(start)) 至 \(slashDate(end))")
        }
        if let date = coverageDate(document) {
            return String(localized: "覆盖至 \(slashDate(date))")
        }
        return String(localized: "账期范围未知")
    }

    static func archivedText(_ document: LedgerImportDocument, relativeTo referenceDate: Date = Date()) -> String {
        guard let date = instantDate(document.modTime) else { return document.modTime }
        let relative = RelativeDateTimeFormatter()
        relative.locale = LedgerLocale.current
        relative.unitsStyle = .full
        return relative.localizedString(for: date, relativeTo: referenceDate)
    }

    static func fullArchivedText(_ document: LedgerImportDocument) -> String {
        guard let date = instantDate(document.modTime) else { return document.modTime }
        return date.formatted(
            .dateTime
                .year()
                .month(.twoDigits)
                .day(.twoDigits)
                .hour(.twoDigits(amPM: .omitted))
                .minute(.twoDigits)
                .locale(LedgerLocale.current)
        )
    }

    static func fileSizeText(_ document: LedgerImportDocument) -> String? {
        guard let size = document.size else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    private static func isLater(_ candidate: LedgerImportDocument, than current: LedgerImportDocument) -> Bool {
        let candidateCoverage = coverageDate(candidate) ?? ""
        let currentCoverage = coverageDate(current) ?? ""
        if candidateCoverage != currentCoverage { return candidateCoverage > currentCoverage }
        return candidate.modTime > current.modTime
    }

    private static func slashDate(_ raw: String) -> String {
        raw.replacingOccurrences(of: "-", with: "/")
    }

    private static func dayDate(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: raw)
    }

    private static func instantDate(_ raw: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: raw) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: raw)
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }
}
