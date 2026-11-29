import Foundation

/// The ledger's `yyyy-MM-dd` day text: Gregorian calendar, POSIX locale.
///
/// Call sites differ only in the time zone the day is read in and whether
/// parsing is strict, so those are the two knobs. `timeZone: nil` keeps the
/// formatter's default (the device time zone when it is created).
enum LedgerDayFormat {
    static func formatter(timeZone: TimeZone? = nil, strict: Bool = false) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if let timeZone { formatter.timeZone = timeZone }
        formatter.dateFormat = "yyyy-MM-dd"
        if strict { formatter.isLenient = false }
        return formatter
    }

    static func string(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(timeZone: timeZone).string(from: date)
    }

    static func date(from text: String, timeZone: TimeZone? = nil) -> Date? {
        formatter(timeZone: timeZone).date(from: text)
    }
}
