import Foundation

/// 示例账本: the sample ledger the App carries (examples/preview-ledger). Its
/// entries are fixed in time, while every page opens on the current month, so
/// a copy is moved forward by whole days until its newest entry is today: the
/// current month then has entries, and none lies in the future. Every dated
/// line moves by the same number of days, so the ledger's order (opens before
/// entries, balance assertions after them) is unchanged.
enum LedgerSampleLedger {
    /// The bundled sample in the App's language: the Chinese one
    /// (examples/preview-ledger) in Chinese, the English one
    /// (examples/sample-ledger-en, the same ledger with English text) otherwise.
    /// Nil in a build without either.
    static var bundled: URL? {
        let name = folderName(forLanguage: Bundle.main.preferredLocalizations.first ?? "en")
        return Bundle.main.url(forResource: name, withExtension: nil)
            ?? Bundle.main.url(forResource: "preview-ledger", withExtension: nil)
    }

    static func folderName(forLanguage language: String) -> String {
        language.lowercased().hasPrefix("zh") ? "preview-ledger" : "sample-ledger-en"
    }

    /// Copies `source` into a fresh temporary folder with every dated line of
    /// its .bean files moved forward so the newest date is `today`'s.
    static func prepare(from source: URL, today: Date = Date(), calendar: Calendar = .init(identifier: .gregorian)) throws -> URL {
        let manager = FileManager.default
        let copy = manager.temporaryDirectory.appendingPathComponent("sample-ledger-\(UUID().uuidString)", isDirectory: true)
        try manager.copyItem(at: source, to: copy)
        let files = (manager.enumerator(at: copy, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "bean" }
        var texts: [URL: String] = [:]
        for file in files { texts[file] = try String(contentsOf: file, encoding: .utf8) }
        let shift = daysToShift(texts.values, today: today, calendar: calendar)
        guard shift > 0 else { return copy }
        for (file, text) in texts {
            try shifted(text, days: shift).write(to: file, atomically: true, encoding: .utf8)
        }
        return copy
    }

    /// Days from the newest dated line to `today`; never negative.
    static func daysToShift<S: Sequence>(_ texts: S, today: Date, calendar: Calendar) -> Int where S.Element == String {
        var newest: Int?
        for text in texts {
            for line in text.split(whereSeparator: \.isNewline) {
                guard let date = leadingDate(line) else { continue }
                let day = dayNumber(year: date.year, month: date.month, day: date.day)
                newest = max(newest ?? day, day)
            }
        }
        guard let newest else { return 0 }
        let now = calendar.dateComponents([.year, .month, .day], from: today)
        guard let year = now.year, let month = now.month, let day = now.day else { return 0 }
        return max(0, dayNumber(year: year, month: month, day: day) - newest)
    }

    /// The text with each line's leading YYYY-MM-DD moved forward by `days`.
    static func shifted(_ text: String, days: Int) -> String {
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            guard let date = leadingDate(Substring(line)) else {
                lines.append(line)
                continue
            }
            let moved = civilDate(dayNumber(year: date.year, month: date.month, day: date.day) + days)
            lines.append(String(format: "%04d-%02d-%02d", moved.year, moved.month, moved.day) + line.dropFirst(10))
        }
        return lines.joined(separator: "\n")
    }

    private static func leadingDate(_ line: Substring) -> (year: Int, month: Int, day: Int)? {
        let head = line.prefix(11)
        guard head.count >= 10 else { return nil }
        let chars = Array(head)
        guard chars[4] == "-", chars[7] == "-", head.count == 10 || chars[10] == " " || chars[10] == "\t",
              let year = Int(String(chars[0..<4])), let month = Int(String(chars[5..<7])), let day = Int(String(chars[8..<10])),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        return (year, month, day)
    }

    /// Days since 1970-01-01 of a proleptic Gregorian date (Howard Hinnant's
    /// days_from_civil), so shifting needs no calendar or time zone.
    static func dayNumber(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// The date of a day number (civil_from_days).
    static func civilDate(_ number: Int) -> (year: Int, month: Int, day: Int) {
        let z = number + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }
}
