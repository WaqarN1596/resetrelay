import Foundation

/// Precision level of an announced reset's target time.
/// Never conflate an inferred expiration deadline with a scheduled reset time.
public enum TimingPrecision: String, Codable, Equatable, Sendable {
    /// Official post gives a specific clock time (e.g., "tomorrow at 4 PM PT").
    case exactTime
    /// Official post gives a day/date without a clock time (e.g., "We will reset again tomorrow").
    case dateOnly
    /// Official post gives a vague part of day or range (e.g., "sometime this afternoon").
    case approximateWindow
    /// No target date or time could be reliably determined.
    case unspecified
}

/// Normalized announcement timing derived from the post text, original post timestamp,
/// and provider metadata (never trusting synthetic midnight deadlines as scheduled times).
public struct AnnouncementTiming: Equatable, Sendable {
    public let precision: TimingPrecision
    /// Only populated when `precision == .exactTime`. Safe to display as a countdown.
    public let scheduledAt: Date?
    /// Calendar day referenced when `precision == .dateOnly` (resolved in source timezone).
    public let expectedDate: Date?
    /// Human-readable date label (e.g., "Dec 29") for date-only announcements.
    public let expectedDateLabel: String?
    /// Human-readable approximate window label (e.g., "this afternoon").
    public let expectedWindowLabel: String?
    /// Internal expiration boundary only — NEVER displayed as a scheduled reset countdown.
    public let expirationDeadline: Date?

    public init(
        precision: TimingPrecision,
        scheduledAt: Date? = nil,
        expectedDate: Date? = nil,
        expectedDateLabel: String? = nil,
        expectedWindowLabel: String? = nil,
        expirationDeadline: Date? = nil
    ) {
        self.precision = precision
        self.scheduledAt = scheduledAt
        self.expectedDate = expectedDate
        self.expectedDateLabel = expectedDateLabel
        self.expectedWindowLabel = expectedWindowLabel
        self.expirationDeadline = expirationDeadline
    }

    public func hasPassedUnconfirmed(now: Date = Date()) -> Bool {
        guard precision == .exactTime, let scheduledAt else { return false }
        return now >= scheduledAt
    }

    /// Popover status headline matching the required presentation matrix.
    public func headline(for state: ResetState, now: Date = Date()) -> String {
        if state == .rollingOut {
            return "Reset rollout in progress"
        }
        guard state == .announced else { return state.headline }
        switch precision {
        case .exactTime:
            return hasPassedUnconfirmed(now: now) ? "Reset scheduled time passed" : "Reset scheduled"
        case .dateOnly, .approximateWindow, .unspecified:
            return "Reset officially announced"
        }
    }

    /// Popover subtitle distinguishing exact times, date-only announcements, and windows.
    public func subtitle(now: Date = Date()) -> String? {
        switch precision {
        case .exactTime:
            guard let scheduledAt else { return nil }
            let formatted = DateParsing.localResetTimestampString(scheduledAt, relativeTo: now)
            if hasPassedUnconfirmed(now: now) {
                return "\(formatted) · awaiting confirmation"
            }
            return "\(formatted) (\(DateParsing.relativeString(from: scheduledAt, relativeTo: now)))"
        case .dateOnly:
            if let label = expectedDateLabel, !label.isEmpty {
                return "Expected \(label) · Exact time unknown"
            }
            return "Exact time unknown"
        case .approximateWindow:
            if let window = expectedWindowLabel, !window.isEmpty {
                if let date = expectedDateLabel, !date.isEmpty, !window.lowercased().contains(date.lowercased()) {
                    return "Expected \(date), \(window) · Approx."
                }
                return "Expected \(window)"
            }
            return "Approximate time · exact time unknown"
        case .unspecified:
            return "Exact time unknown"
        }
    }

    /// Menu bar compact text when display mode permits event labels/countdowns.
    public func menuBarLabel(now: Date = Date()) -> String {
        switch precision {
        case .exactTime:
            guard let scheduledAt else { return "Soon" }
            let remaining = scheduledAt.timeIntervalSince(now)
            if remaining <= 0 {
                return "Due"
            }
            return DateParsing.compactDuration(remaining)
        case .dateOnly, .approximateWindow, .unspecified:
            return "Soon"
        }
    }
}

public enum AnnouncementTimingResolver {
    private static let defaultSourceTimeZone = TimeZone(identifier: "America/Los_Angeles")!
    private static let monthDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d"
        return f
    }()

    /// Resolves honest announcement timing from post text + post timestamp + optional provider metadata.
    /// Relative dates ("tomorrow", "today") are strictly anchored to `postTimestamp` in the source timezone.
    public static func resolve(
        text: String,
        postTimestamp: Date,
        providerDeadline: Date? = nil,
        providerTimeZoneID: String? = nil,
        providerWindowLabel: String? = nil
    ) -> AnnouncementTiming {
        let tz = providerTimeZoneID.flatMap(TimeZone.init(identifier:)) ?? defaultSourceTimeZone
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz

        let lower = text.lowercased()
        let baseDayStart = cal.startOfDay(for: postTimestamp)

        // Determine target day relative to ORIGINAL post timestamp
        var targetDay: Date?
        var dayOffset: Int?
        var explicitDate = false

        if lower.contains("tomorrow") {
            dayOffset = 1
            targetDay = cal.date(byAdding: .day, value: 1, to: baseDayStart)
        } else if lower.contains("today") || lower.contains("tonight") || lower.contains("this afternoon") || lower.contains("this evening") || lower.contains("this morning") {
            dayOffset = 0
            targetDay = baseDayStart
        } else if let weekdayTarget = matchUpcomingWeekday(in: lower, from: baseDayStart, calendar: cal) {
            targetDay = weekdayTarget
        } else if let monthDay = matchMonthDay(in: lower, relativeTo: postTimestamp, calendar: cal) {
            targetDay = monthDay
            explicitDate = true
        }

        // 1. Check for explicit clock time in the text (e.g. "4 PM PT", "4:30pm PST", "16:00 UTC", "at 4pm")
        if let clock = matchExplicitClockTime(in: text) {
            var timeCal = Calendar(identifier: .gregorian)
            let timeTZ = clock.timeZone ?? tz
            timeCal.timeZone = timeTZ

            let anchorBase: Date
            if let explicitTarget = targetDay, explicitDate {
                // Keep month/day as written in the clock's timezone
                let c = cal.dateComponents([.year, .month, .day], from: explicitTarget)
                anchorBase = timeCal.date(from: c) ?? postTimestamp
            } else if let offset = dayOffset {
                anchorBase = timeCal.date(byAdding: .day, value: offset, to: timeCal.startOfDay(for: postTimestamp)) ?? postTimestamp
            } else if let td = targetDay {
                let c = cal.dateComponents([.year, .month, .day], from: td)
                anchorBase = timeCal.date(from: c) ?? postTimestamp
            } else {
                anchorBase = timeCal.startOfDay(for: postTimestamp)
            }

            if var scheduled = timeCal.date(bySettingHour: clock.hour, minute: clock.minute, second: 0, of: anchorBase) {
                // If no day keyword was given and the time already passed relative to postTimestamp, bump to next day
                if targetDay == nil && scheduled < postTimestamp.addingTimeInterval(-300) {
                    scheduled = timeCal.date(byAdding: .day, value: 1, to: scheduled) ?? scheduled
                }
                return AnnouncementTiming(
                    precision: .exactTime,
                    scheduledAt: scheduled,
                    expectedDate: timeCal.startOfDay(for: scheduled),
                    expectedDateLabel: formatMonthDay(scheduled, timeZone: .current),
                    expectedWindowLabel: nil,
                    expirationDeadline: scheduled.addingTimeInterval(6 * 3600)
                )
            }
        }

        // 2. Check for approximate window phrases ("this afternoon", "tomorrow morning", "later today", etc.)
        if let window = matchApproximateWindow(in: lower) {
            let label = targetDay.map { formatMonthDay($0, timeZone: tz) }
            let expiry = targetDay.flatMap { endOfDay(for: $0, calendar: cal) } ?? providerDeadline
            return AnnouncementTiming(
                precision: .approximateWindow,
                scheduledAt: nil,
                expectedDate: targetDay,
                expectedDateLabel: label,
                expectedWindowLabel: window,
                expirationDeadline: expiry
            )
        }

        // 3. Date-only announcement (e.g., "We will reset again tomorrow")
        if let td = targetDay {
            let expiry = endOfDay(for: td, calendar: cal) ?? providerDeadline
            return AnnouncementTiming(
                precision: .dateOnly,
                scheduledAt: nil,
                expectedDate: td,
                expectedDateLabel: formatMonthDay(td, timeZone: tz),
                expectedWindowLabel: nil,
                expirationDeadline: expiry
            )
        }

        // 4. Provider supplied a deadline — ONLY treat as exact if it does NOT look like a synthetic end-of-day cutoff
        if let deadline = providerDeadline {
            if !isSyntheticEndOfDay(deadline, providerWindowLabel: providerWindowLabel, timeZone: tz) {
                return AnnouncementTiming(
                    precision: .exactTime,
                    scheduledAt: deadline,
                    expectedDate: cal.startOfDay(for: deadline),
                    expectedDateLabel: formatMonthDay(deadline, timeZone: .current),
                    expectedWindowLabel: nil,
                    expirationDeadline: deadline.addingTimeInterval(6 * 3600)
                )
            }
            // Synthetic end-of-day deadline: extract the calendar day honestly without a fake clock countdown
            let adjustedDay = deadline.addingTimeInterval(-60) // 23:59 stays on same day; 00:00 next day steps back to target day
            let dayStart = cal.startOfDay(for: adjustedDay)
            return AnnouncementTiming(
                precision: .dateOnly,
                scheduledAt: nil,
                expectedDate: dayStart,
                expectedDateLabel: formatMonthDay(dayStart, timeZone: tz),
                expectedWindowLabel: nil,
                expirationDeadline: deadline
            )
        }

        return AnnouncementTiming(
            precision: .unspecified,
            scheduledAt: nil,
            expectedDate: nil,
            expectedDateLabel: nil,
            expectedWindowLabel: nil,
            expirationDeadline: postTimestamp.addingTimeInterval(36 * 3600)
        )
    }

    /// Detects synthetic end-of-day / midnight cutoffs produced by trackers (e.g. "end of Tuesday",
    /// "By 12:00 AM PT", `23:59:59`, `00:00:00`).
    public static func isSyntheticEndOfDay(
        _ date: Date,
        providerWindowLabel: String? = nil,
        timeZone: TimeZone = TimeZone(identifier: "America/Los_Angeles")!
    ) -> Bool {
        if let label = providerWindowLabel?.lowercased() {
            if label.contains("end of ") || label.contains("12:00 am") || label.contains("midnight") {
                return true
            }
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.hour, .minute, .second], from: date)
        let h = comps.hour ?? -1
        let m = comps.minute ?? -1
        if h == 0 && m == 0 { return true }
        if h == 23 && m >= 58 { return true }
        return false
    }

    private static func endOfDay(for dayStart: Date, calendar: Calendar) -> Date? {
        guard let next = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return nil }
        return next.addingTimeInterval(-1)
    }

    private static func formatMonthDay(_ date: Date, timeZone: TimeZone) -> String {
        monthDayFormatter.timeZone = timeZone
        return monthDayFormatter.string(from: date)
    }

    private static func matchApproximateWindow(in lower: String) -> String? {
        let phrases: [(String, String)] = [
            ("this morning", "this morning"),
            ("this afternoon", "this afternoon"),
            ("this evening", "this evening"),
            ("tonight", "tonight"),
            ("later today", "later today"),
            ("tomorrow morning", "morning"),
            ("tomorrow afternoon", "afternoon"),
            ("tomorrow evening", "evening"),
            ("tomorrow night", "night"),
            ("sometime today", "sometime today"),
            ("sometime tomorrow", "sometime tomorrow"),
            ("in the morning", "in the morning"),
            ("in the afternoon", "in the afternoon"),
            ("in the evening", "in the evening"),
        ]
        for (needle, label) in phrases {
            if lower.contains(needle) { return label }
        }
        return nil
    }

    private static func matchUpcomingWeekday(in lower: String, from baseDayStart: Date, calendar: Calendar) -> Date? {
        let weekdays: [(String, Int)] = [
            ("sunday", 1), ("monday", 2), ("tuesday", 3), ("wednesday", 4),
            ("thursday", 5), ("friday", 6), ("saturday", 7)
        ]
        for (name, targetWeekday) in weekdays {
            guard lower.range(of: "\\b\(name)\\b", options: .regularExpression) != nil else { continue }
            let current = calendar.component(.weekday, from: baseDayStart)
            var diff = targetWeekday - current
            if diff <= 0 { diff += 7 }
            return calendar.date(byAdding: .day, value: diff, to: baseDayStart)
        }
        return nil
    }

    private static func matchMonthDay(in lower: String, relativeTo ref: Date, calendar: Calendar) -> Date? {
        let pattern = "\\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\\s+(\\d{1,2})(?:st|nd|rd|th)?\\b"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []),
              let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
              let mRange = Range(match.range(at: 1), in: lower),
              let dRange = Range(match.range(at: 2), in: lower),
              let day = Int(lower[dRange]), (1...31).contains(day) else {
            return nil
        }
        let mPrefix = String(lower[mRange].prefix(3))
        let map = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]
        guard let month = map[mPrefix] else { return nil }
        let year = calendar.component(.year, from: ref)
        var comps = DateComponents(year: year, month: month, day: day)
        guard var candidate = calendar.date(from: comps) else { return nil }
        if candidate < ref.addingTimeInterval(-2 * 86400) {
            comps.year = year + 1
            candidate = calendar.date(from: comps) ?? candidate
        }
        return candidate
    }

    private static func matchExplicitClockTime(in text: String) -> (hour: Int, minute: Int, timeZone: TimeZone?)? {
        // Matches e.g. "4 PM PT", "4:30pm PST", "16:00 UTC", "at 10am EST", "noon PT"
        let pattern = #"(?i)\b(\d{1,2})(?::(\d{2}))?\s*(am|pm)(?:\s+(pt|pst|pdt|et|est|edt|ct|cst|cdt|mt|mst|mdt|utc|gmt))?\b"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let hRange = Range(match.range(at: 1), in: text),
           let rawHour = Int(text[hRange]), (1...12).contains(rawHour),
           let apRange = Range(match.range(at: 3), in: text) {
            let minute = Range(match.range(at: 2), in: text).flatMap { Int(text[$0]) } ?? 0
            guard (0...59).contains(minute) else { return nil }
            let ap = text[apRange].lowercased()
            var hour = rawHour % 12
            if ap == "pm" { hour += 12 }
            let tz = Range(match.range(at: 4), in: text).flatMap { resolveTimeZone(String(text[$0])) }
            return (hour, minute, tz)
        }

        let pattern24 = #"(?i)\b([01]?\d|2[0-3]):([0-5]\d)\s*(utc|gmt|pt|pst|pdt|et|est|edt|ct|cst|cdt|mt|mst|mdt)\b"#
        if let regex = try? NSRegularExpression(pattern: pattern24),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let hRange = Range(match.range(at: 1), in: text),
           let mRange = Range(match.range(at: 2), in: text),
           let tzRange = Range(match.range(at: 3), in: text),
           let hour = Int(text[hRange]), let minute = Int(text[mRange]) {
            return (hour, minute, resolveTimeZone(String(text[tzRange])))
        }

        return nil
    }

    private static func resolveTimeZone(_ abbr: String) -> TimeZone? {
        switch abbr.lowercased() {
        case "pt": return TimeZone(identifier: "America/Los_Angeles")
        case "pst": return TimeZone(secondsFromGMT: -8 * 3600)
        case "pdt": return TimeZone(secondsFromGMT: -7 * 3600)
        case "et": return TimeZone(identifier: "America/New_York")
        case "est": return TimeZone(secondsFromGMT: -5 * 3600)
        case "edt": return TimeZone(secondsFromGMT: -4 * 3600)
        case "ct": return TimeZone(identifier: "America/Chicago")
        case "cst": return TimeZone(secondsFromGMT: -6 * 3600)
        case "cdt": return TimeZone(secondsFromGMT: -5 * 3600)
        case "mt": return TimeZone(identifier: "America/Denver")
        case "mst": return TimeZone(secondsFromGMT: -7 * 3600)
        case "mdt": return TimeZone(secondsFromGMT: -6 * 3600)
        case "utc", "gmt": return TimeZone(secondsFromGMT: 0)
        default: return nil
        }
    }
}
