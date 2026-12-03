import Foundation

/// 示例账本: the sample ledger the App carries (examples/preview-ledger). Its
/// entries are fixed in time, while every page opens on the current month, so
/// a copy is moved forward by whole months until its newest month is this one;
/// a sample from last spring would otherwise look empty.
enum LedgerSampleLedger {
    /// The bundled sample, nil in a build without it.
    static var bundled: URL? { Bundle.main.url(forResource: "preview-ledger", withExtension: nil) }

    /// Copies `source` into a fresh temporary folder with every dated line of
    /// its .bean files moved forward so the newest month is `today`'s.
    static func prepare(from source: URL, today: Date = Date(), calendar: Calendar = .init(identifier: .gregorian)) throws -> URL {
        let manager = FileManager.default
        let copy = manager.temporaryDirectory.appendingPathComponent("sample-ledger-\(UUID().uuidString)", isDirectory: true)
        try manager.copyItem(at: source, to: copy)
        let files = (manager.enumerator(at: copy, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "bean" }
        var texts: [URL: String] = [:]
        for file in files { texts[file] = try String(contentsOf: file, encoding: .utf8) }
        let shift = monthsToShift(texts.values, today: today, calendar: calendar)
        guard shift > 0 else { return copy }
        for (file, text) in texts {
            try shifted(text, months: shift).write(to: file, atomically: true, encoding: .utf8)
        }
        return copy
    }

    /// Whole months from the newest dated line to `today`'s month; never
    /// negative.
    static func monthsToShift<S: Sequence>(_ texts: S, today: Date, calendar: Calendar) -> Int where S.Element == String {
        var newest: (year: Int, month: Int)?
        for text in texts {
            for line in text.split(whereSeparator: \.isNewline) {
                guard let date = leadingDate(line) else { continue }
                if newest.map({ ($0.year, $0.month) < (date.year, date.month) }) ?? true {
                    newest = (date.year, date.month)
                }
            }
        }
        guard let newest else { return 0 }
        let now = calendar.dateComponents([.year, .month], from: today)
        return max(0, ((now.year ?? newest.year) * 12 + (now.month ?? newest.month)) - (newest.year * 12 + newest.month))
    }

    /// The text with each line's leading YYYY-MM-DD moved forward by
    /// `months`; a day past the new month's end becomes its last day.
    static func shifted(_ text: String, months: Int) -> String {
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            guard let date = leadingDate(Substring(line)) else {
                lines.append(line)
                continue
            }
            let index = date.year * 12 + (date.month - 1) + months
            let year = index / 12, month = index % 12 + 1
            let day = min(date.day, daysIn(year: year, month: month))
            lines.append(String(format: "%04d-%02d-%02d", year, month, day) + line.dropFirst(10))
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

    private static func daysIn(year: Int, month: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }
}
