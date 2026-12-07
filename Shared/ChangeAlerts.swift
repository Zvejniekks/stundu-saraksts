import Foundation
import UserNotifications

/// Change notifications, shared by the app and the widget. The widget reloads about every
/// 30 minutes, which is more often than iOS runs the app in the background.
enum ChangeAlerts {
    /// Today (until school ends) and the next school day.
    static func datesToCheck(now: Date = Date()) -> [Date] {
        let c = SchoolDate.calendar
        var dates: [Date] = []
        let today = c.startOfDay(for: now)
        if SchoolDate.day(today) < 5, c.component(.hour, from: now) < 17 { dates.append(today) }
        let next = WidgetSelection.schoolDay(c.date(byAdding: .day, value: 1, to: today)!)
        if !dates.contains(next) { dates.append(next) }
        return dates
    }

    /// Posts the day's changes for `group` that this process has not announced yet.
    static func notify(_ day: SubstitutionDay, group: SchoolGroup, date: Date) async {
        let fresh = SubstitutionAlerts.unseen(day.entries(for: group), date: day.date)
        guard !fresh.isEmpty else { return }
        await post(fresh, date: date, key: day.date)
        SubstitutionAlerts.markSeen(fresh, date: day.date)
    }

    static func body(_ entries: [SubstitutionEntry]) -> String {
        entries.prefix(4).map { $0.firstPeriod == nil ? $0.summary : "\($0.periodText) st.: \($0.summary)" }
            .joined(separator: "\n") + (entries.count > 4 ? "\n+ vēl \(entries.count - 4)" : "")
    }

    /// The same changes always get the same id, so the app and the widget do not both announce them.
    static func identifier(_ entries: [SubstitutionEntry], key: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325  // FNV-1a: Swift's hashValue differs between launches.
        for byte in entries.map(\.id).sorted().joined(separator: "\n").utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        return "changes-\(key)-\(String(hash, radix: 16))"
    }

    private static func post(_ entries: [SubstitutionEntry], date: Date, key: String) async {
        let center = UNUserNotificationCenter.current()
        let id = identifier(entries, key: key)
        guard !(await center.deliveredNotifications()).contains(where: { $0.request.identifier == id }) else { return }
        let c = SchoolDate.calendar
        let when = c.isDateInToday(date) ? "Šodien" : (c.isDateInTomorrow(date) ? "Rīt" : SchoolDate.dayNames[SchoolDate.day(date)])
        let content = UNMutableNotificationContent()
        content.title = "Stundu izmaiņas · \(when)"
        content.body = body(entries)
        content.sound = .default
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
