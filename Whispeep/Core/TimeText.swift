import Foundation

enum TimeText {
    /// 0:07 / 12:44 / 1:02:10
    static func clock(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    /// 1.8초 / 4.2초
    static func seconds(_ value: TimeInterval) -> String {
        if value < 10 {
            return String(format: "%.1f초", value)
        }
        return String(format: "%.0f초", value)
    }

    /// "3분 12초" style summary used in lists.
    static func summary(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total)초" }
        let m = total / 60
        let s = total % 60
        if m < 60 {
            return s == 0 ? "\(m)분" : "\(m)분 \(s)초"
        }
        let h = m / 60
        return "\(h)시간 \(m % 60)분"
    }

    static func dayLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "오늘" }
        if calendar.isDateInYesterday(date) { return "어제" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = calendar.isDate(date, equalTo: Date(), toGranularity: .year)
            ? "M월 d일"
            : "yyyy년 M월 d일"
        return formatter.string(from: date)
    }

    static func timeOfDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "a h:mm"
        return formatter.string(from: date)
    }
}
