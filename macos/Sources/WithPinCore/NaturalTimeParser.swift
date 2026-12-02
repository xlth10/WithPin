import Foundation

public struct ParsedTaskInput: Equatable {
    public var title: String
    public var due: Date?
    public var remind: Date?
    public var matchedText: String?

    public init(title: String, due: Date? = nil, remind: Date? = nil, matchedText: String? = nil) {
        self.title = title
        self.due = due
        self.remind = remind
        self.matchedText = matchedText
    }
}

/// Pure-local, zero-latency Chinese natural-language date/time parser for quick task capture.
/// Handles expressions like:
/// - "30分钟后关火", "半小时后提醒我开会", "2小时后回电话"
/// - "下午3点给小王发报价", "明天上午10点评审", "今晚8点半健身"
/// - "周五下午5点前交方案", "明天前确认报价", "下周一 9:30 例会", "12月5日 14:00 面试"
public enum NaturalTimeParser {
    public static func parse(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> ParsedTaskInput {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ParsedTaskInput(title: "") }

        if let relative = parseRelative(trimmed, now: now) {
            return relative
        }
        if let absolute = parseAbsolute(trimmed, now: now, calendar: calendar) {
            return absolute
        }
        return ParsedTaskInput(title: trimmed)
    }

    private static func parseRelative(_ input: String, now: Date) -> ParsedTaskInput? {
        // 半小时后 / 10分钟后 / 2小时后
        let halfPattern = #"(?:^|\s)半(?:个)?小时(?:以)?后(?:提醒(?:我)?)?"#
        if let match = firstMatch(halfPattern, in: input) {
            let target = now.addingTimeInterval(30 * 60)
            let cleaned = stripMatch(match, from: input)
            guard !cleaned.isEmpty else { return nil }
            return ParsedTaskInput(title: cleaned, due: nil, remind: target, matchedText: matchText(match, in: input))
        }

        let numPattern = #"(?:^|\s)(\d{1,3}|[一二两三四五六七八九十]+)\s*(分钟|分|小时|个小时)(?:以)?后(?:提醒(?:我)?)?"#
        if let match = firstMatch(numPattern, in: input),
           let valueText = capture(1, in: match, of: input),
           let unit = capture(2, in: match, of: input),
           let count = parseNumber(valueText), count > 0 {
            let seconds: TimeInterval = unit.contains("小时") ? TimeInterval(count * 3600) : TimeInterval(count * 60)
            let target = now.addingTimeInterval(seconds)
            let cleaned = stripMatch(match, from: input)
            guard !cleaned.isEmpty else { return nil }
            return ParsedTaskInput(title: cleaned, due: nil, remind: target, matchedText: matchText(match, in: input))
        }
        return nil
    }

    private static func parseAbsolute(_ input: String, now: Date, calendar: Calendar) -> ParsedTaskInput? {
        // Day prefix (optional if explicit time-of-day is present) + optional time + optional 前/截止/提醒我
        let dayPart = #"(?:今天|今日|今晚|今早|明天|明日|明早|明晚|后天|大后天|本周末|周末|下周[一二三四五六日天]|周[一二三四五六日天]|星期[一二三四五六日天]|\d{1,2}月\d{1,2}[日号]?)"#
        let periodPart = #"(?:凌晨|早上|早|上午|中午|下午|傍晚|晚上|晚)"#
        let clockPart = #"(?:\d{1,2}[:：]\d{2}|(?:\d{1,2}|[一二两三四五六七八九十]{1,3})点(?:半|\d{1,2}分?|[一二三四五六七八九十]{1,3}分?)?)"#

        let pattern = "(?:^|\\s)(?:(\(dayPart))?\\s*(\(periodPart))?\\s*(\(clockPart))|(\(dayPart)))\\s*(之前|前|截止)?\\s*(提醒(?:我)?)?"
        guard let match = firstMatch(pattern, in: input) else { return nil }

        let dayWithClock = capture(1, in: match, of: input)
        let period = capture(2, in: match, of: input)
        let clock = capture(3, in: match, of: input)
        let dayOnly = capture(4, in: match, of: input)
        let dueMarker = capture(5, in: match, of: input)
        let remindMarker = capture(6, in: match, of: input)

        let dayToken = dayWithClock ?? dayOnly
        // Avoid matching bare words with neither day nor clock
        if dayToken == nil && clock == nil { return nil }
        // Require period or day when clock is bare Chinese "一点" to prevent false positives like "一点想法"
        if dayToken == nil && period == nil, let clock, !clock.contains(":"), !clock.contains("："), clock.first?.isNumber != true {
            return nil
        }

        let cleaned = stripMatch(match, from: input)
        guard !cleaned.isEmpty else { return nil }

        guard var baseDay = resolveDay(dayToken, now: now, calendar: calendar) else { return nil }
        var effectivePeriod = period
        if effectivePeriod == nil, let dayToken {
            if dayToken.contains("晚") { effectivePeriod = "晚上" }
            else if dayToken.contains("早") { effectivePeriod = "早上" }
        }

        let hasExplicitClock = clock != nil
        var hour = 18
        var minute = 0
        if let clock {
            guard let hm = parseClock(clock, period: effectivePeriod) else { return nil }
            hour = hm.hour
            minute = hm.minute
        } else if let effectivePeriod {
            switch effectivePeriod {
            case "早上", "早", "上午": hour = 9
            case "中午": hour = 12
            case "下午": hour = 15
            case "傍晚", "晚上", "晚": hour = 20
            default: hour = 18
            }
        }

        guard var resolved = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: baseDay) else { return nil }
        // If no explicit day was given and the time already passed today, roll to tomorrow.
        if dayToken == nil && resolved <= now {
            if let tomorrow = calendar.date(byAdding: .day, value: 1, to: resolved) {
                resolved = tomorrow
            }
        }
        baseDay = resolved

        let isDue = dueMarker != nil || (!hasExplicitClock && remindMarker == nil && effectivePeriod == nil)
        let isRemind = remindMarker != nil || (hasExplicitClock && dueMarker == nil) || (effectivePeriod != nil && dueMarker == nil)

        return ParsedTaskInput(
            title: cleaned,
            due: isDue ? baseDay : nil,
            remind: isRemind ? baseDay : nil,
            matchedText: matchText(match, in: input)
        )
    }

    private static func resolveDay(_ token: String?, now: Date, calendar: Calendar) -> Date? {
        let startOfToday = calendar.startOfDay(for: now)
        guard let token else { return startOfToday }
        switch token {
        case "今天", "今日", "今晚", "今早":
            return startOfToday
        case "明天", "明日", "明早", "明晚":
            return calendar.date(byAdding: .day, value: 1, to: startOfToday)
        case "后天":
            return calendar.date(byAdding: .day, value: 2, to: startOfToday)
        case "大后天":
            return calendar.date(byAdding: .day, value: 3, to: startOfToday)
        case "本周末", "周末":
            let wd = calendar.component(.weekday, from: now) // 1=Sun .. 7=Sat
            let days = (7 - wd + 7) % 7
            return calendar.date(byAdding: .day, value: days == 0 ? 0 : days, to: startOfToday)
        default:
            break
        }

        if token.hasPrefix("下周") || token.hasPrefix("周") || token.hasPrefix("星期") {
            let isNextWeek = token.hasPrefix("下周")
            guard let lastChar = token.last, let targetWeekday = weekdayNumber(lastChar) else { return nil }
            let currentWeekday = calendar.component(.weekday, from: now) // 1=Sun, 2=Mon..7=Sat
            let currentMondayOffset = (currentWeekday + 5) % 7
            let targetMondayOffset = (targetWeekday + 5) % 7
            var delta = targetMondayOffset - currentMondayOffset
            if isNextWeek {
                delta += 7
            } else if delta < 0 {
                delta += 7
            }
            return calendar.date(byAdding: .day, value: delta, to: startOfToday)
        }

        if let match = firstMatch(#"^(\d{1,2})月(\d{1,2})[日号]?$"#, in: token),
           let mStr = capture(1, in: match, of: token), let dStr = capture(2, in: match, of: token),
           let month = Int(mStr), let day = Int(dStr), (1...12).contains(month), (1...31).contains(day) {
            var comps = calendar.dateComponents([.year], from: now)
            comps.month = month
            comps.day = day
            guard var date = calendar.date(from: comps) else { return nil }
            if date < startOfToday, let nextYear = calendar.date(byAdding: .year, value: 1, to: date) {
                date = nextYear
            }
            return date
        }
        return nil
    }

    private static func weekdayNumber(_ char: Character) -> Int? {
        switch char {
        case "日", "天": return 1
        case "一": return 2
        case "二": return 3
        case "三": return 4
        case "四": return 5
        case "五": return 6
        case "六": return 7
        default: return nil
        }
    }

    private static func parseClock(_ token: String, period: String?) -> (hour: Int, minute: Int)? {
        var hour: Int?
        var minute = 0
        let normalized = token.replacingOccurrences(of: "：", with: ":")
        if normalized.contains(":") {
            let parts = normalized.split(separator: ":")
            guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
            hour = h
            minute = m
        } else if let dotIndex = normalized.firstIndex(of: "点") {
            let hStr = String(normalized[..<dotIndex])
            let tail = String(normalized[normalized.index(after: dotIndex)...]).replacingOccurrences(of: "分", with: "")
            hour = parseNumber(hStr)
            if tail == "半" {
                minute = 30
            } else if !tail.isEmpty {
                guard let parsedMin = parseNumber(tail) else { return nil }
                minute = parsedMin
            }
        }
        guard var h = hour, (0...23).contains(h), (0...59).contains(minute) else { return nil }
        if let period {
            if ["下午", "傍晚", "晚上", "晚"].contains(period), h >= 1 && h <= 11 {
                h += 12
            } else if period == "中午", h >= 1 && h <= 5 {
                h += 12
            } else if period == "凌晨", h == 12 {
                h = 0
            }
        }
        return (h, minute)
    }

    private static func parseNumber(_ text: String) -> Int? {
        if let direct = Int(text) { return direct }
        let digits: [Character: Int] = ["零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        if text == "十" { return 10 }
        if text.contains("十") {
            let parts = text.split(separator: "十", omittingEmptySubsequences: false)
            let tens = parts[0].isEmpty ? 1 : (parts[0].count == 1 ? digits[parts[0].first!] : nil)
            let ones = parts.count > 1 && !parts[1].isEmpty ? (parts[1].count == 1 ? digits[parts[1].first!] : nil) : 0
            if let tens, let ones { return tens * 10 + ones }
            return nil
        }
        if text.count == 1, let first = text.first { return digits[first] }
        return nil
    }

    private static func firstMatch(_ pattern: String, in text: String) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func capture(_ index: Int, in match: NSTextCheckingResult, of text: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let nsRange = match.range(at: index)
        guard nsRange.location != NSNotFound, let range = Range(nsRange, in: text) else { return nil }
        return String(text[range])
    }

    private static func matchText(_ match: NSTextCheckingResult, in text: String) -> String {
        guard let range = Range(match.range, in: text) else { return "" }
        return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripMatch(_ match: NSTextCheckingResult, from text: String) -> String {
        guard let range = Range(match.range, in: text) else { return text }
        var copy = text
        copy.replaceSubrange(range, with: " ")
        let collapsed = copy.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return collapsed.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,。:：、")))
    }
}
