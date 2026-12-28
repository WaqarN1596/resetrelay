import Foundation

public enum DateParsing {
    private static let lock = NSLock()

    private static let isoWithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoStandard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let isoDateOnly: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let rfc822Formatters: [DateFormatter] = {
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "dd MMM yyyy HH:mm:ss zzz"
        ]
        return formats.map { fmt in
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: 0)
            f.dateFormat = fmt
            return f
        }
    }()

    private static let compactGUIDFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f
    }()

    private static let localDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.timeZone = .current
        return f
    }()

    private static let localSameYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM d, j:mm")
        f.timeZone = .current
        return f
    }()

    private static let localShortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        f.timeZone = .current
        return f
    }()

    private static let localHourFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h a"
        f.timeZone = .current
        return f
    }()

    public static func parseUTC(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        lock.lock()
        defer { lock.unlock() }
        if let d = isoWithFractional.date(from: trimmed) { return d }
        if let d = isoStandard.date(from: trimmed) { return d }
        for f in rfc822Formatters {
            if let d = f.date(from: trimmed) { return d }
        }
        if let d = isoDateOnly.date(from: trimmed) { return d }
        return nil
    }

    public static func parseCompactUTC(_ raw: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return compactGUIDFormatter.date(from: raw)
    }

    public static func relativeString(from date: Date, relativeTo now: Date = Date()) -> String {
        let interval = now.timeIntervalSince(date)
        if interval < 0 {
            return "in \(compactDuration(abs(interval)))"
        }
        if interval < 60 { return "just now" }
        return "\(compactDuration(interval)) ago"
    }

    /// Simplified relative timestamp for signal cards: minute precision under 1h,
    /// coarse unit (e.g. "16h ago", "2d ago") once >= 1h.
    public static func signalRelativeString(from date: Date, relativeTo now: Date = Date()) -> String {
        let interval = now.timeIntervalSince(date)
        if interval < 0 {
            return "in \(compactDuration(abs(interval)))"
        }
        if interval < 60 { return "just now" }
        let total = Int(interval)
        if total < 3600 {
            return "\(total / 60)m ago"
        }
        if total < 86400 {
            return "\(total / 3600)h ago"
        }
        return "\(total / 86400)d ago"
    }

    public static func compactDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        if minutes > 0 {
            return "\(minutes)m"
        }
        return "\(total)s"
    }

    public static func localDateTimeString(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        localDateTimeFormatter.timeZone = .current
        return localDateTimeFormatter.string(from: date)
    }

    /// Formats a reset timestamp in the user's local timezone, omitting the year
    /// when the reset occurred in the current calendar year (e.g. "Dec 27 at 7:02 PM").
    public static func localResetTimestampString(_ date: Date, relativeTo now: Date = Date()) -> String {
        var cal = Calendar.current
        cal.timeZone = .current
        let sameYear = cal.component(.year, from: date) == cal.component(.year, from: now)
        lock.lock()
        defer { lock.unlock() }
        if sameYear {
            localSameYearFormatter.timeZone = .current
            let formatted = localSameYearFormatter.string(from: date)
            return formatted.replacingOccurrences(of: ", ", with: " at ")
        }
        localDateTimeFormatter.timeZone = .current
        return localDateTimeFormatter.string(from: date)
    }

    public static func localShortTimeString(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        localShortTimeFormatter.timeZone = .current
        return localShortTimeFormatter.string(from: date)
    }

    /// Converts a UTC hour window label like "8 PM - 11 PM" into the user's local timezone.
    public static func localWindowFromUTCHours(startHourUTC: Int, endHourUTC: Int) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date()
        guard let start = cal.date(bySettingHour: startHourUTC, minute: 0, second: 0, of: now),
              let end = cal.date(bySettingHour: endHourUTC, minute: 0, second: 0, of: now) else {
            return "\(startHourUTC):00–\(endHourUTC):00 UTC"
        }
        lock.lock()
        defer { lock.unlock() }
        localHourFormatter.timeZone = .current
        let tz = TimeZone.current.abbreviation() ?? "local"
        return "\(localHourFormatter.string(from: start))–\(localHourFormatter.string(from: end)) \(tz)"
    }
}

public enum TextSanitizer {
    /// Trims control characters, collapses excessive whitespace, and caps length for untrusted external text.
    public static func clean(_ raw: String?, maxLength: Int = 500) -> String {
        guard let raw else { return "" }
        let filteredScalars = raw.unicodeScalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" || scalar == " " { return true }
            return !CharacterSet.controlCharacters.contains(scalar)
        }
        let collapsed = String(String.UnicodeScalarView(filteredScalars))
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if collapsed.count <= maxLength {
            return collapsed
        }
        let idx = collapsed.index(collapsed.startIndex, offsetBy: maxLength)
        return String(collapsed[..<idx]).trimmingCharacters(in: .whitespaces) + "…"
    }

    public static func extractXPostID(from rawURL: String?) -> String? {
        guard let rawURL, !rawURL.isEmpty else { return nil }
        guard let url = URL(string: rawURL),
              let host = url.host?.lowercased(),
              host == "x.com" || host == "twitter.com" || host.hasSuffix(".x.com") || host.hasSuffix(".twitter.com") else {
            return nil
        }
        let parts = url.pathComponents
        if let statusIdx = parts.firstIndex(of: "status"), statusIdx + 1 < parts.count {
            let candidate = parts[statusIdx + 1]
            if candidate.allSatisfy(\.isNumber), candidate.count >= 10 {
                return candidate
            }
        }
        return nil
    }

    public static func safeExternalURL(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }
        return url
    }
}
