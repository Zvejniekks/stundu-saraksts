import Foundation

enum WidgetSelection {
    static let nextDayHour = 17
    // Weekends count as the coming Monday.
    static func schoolDay(_ date: Date) -> Date {
        let start = SchoolDate.calendar.startOfDay(for: date)
        guard SchoolDate.day(start) >= 5 else { return start }
        return SchoolDate.calendar.date(byAdding: .day, value: 7, to: SchoolDate.monday(start))!
    }
    // The day the day widget shows: from 17:00 it is already the next school day.
    static func displayDate(_ now: Date) -> Date {
        let c = SchoolDate.calendar
        guard c.component(.hour, from: now) >= nextDayHour else { return schoolDay(now) }
        return schoolDay(c.date(byAdding: .day, value: 1, to: now)!)
    }
    static func nextDaySwitch(after now: Date) -> Date {
        let c = SchoolDate.calendar
        let today = c.date(bySettingHour: nextDayHour, minute: 0, second: 0, of: now)!
        return today > now ? today : c.date(byAdding: .day, value: 1, to: today)!
    }
    static func week(from weeks: [PublishedWeek], now: Date) -> PublishedWeek? {
        week(from: weeks, on: displayDate(now))
    }
    static func week(from weeks: [PublishedWeek], on date: Date) -> PublishedWeek? {
        weeks.filter { $0.contains(date) }.max { $0.from < $1.from }
            ?? weeks.filter { $0.from > date }.min { $0.from < $1.from }
            ?? weeks.max { $0.from < $1.from }
    }
    static func prepare(_ schedule: SchoolSchedule, group: String, shortenedDates: Set<String>,
                        changes: [String: SubstitutionDay] = [:]) -> SchoolSchedule {
        let own = (schedule.group(matching: group).map { schedule.lessons(for: $0.id) } ?? []).filter { !$0.isLunch }
        let monday = SchoolDate.monday(schedule.week.from)
        let parts = own.flatMap { lesson -> [SchoolLesson] in
            let date = SchoolDate.calendar.date(byAdding: .day, value: lesson.day, to: monday)!
            return lesson.splitPeriods(on: date, shortened: shortenedDates.contains(BellTimes.dateKey(date)))
        }
        return SchoolSchedule(week: schedule.week, groups: schedule.groups, lessons: parts, fetchedAt: schedule.fetchedAt)
            .applyingShortenedDates(shortenedDates)
            .applyingChanges(changes, group: schedule.group(matching: group))
    }
    /// Lunch time per weekday ("12:10–12:40") for the day widget, read before lunch is removed.
    static func lunchTimes(_ schedule: SchoolSchedule, group: String, shortenedDates: Set<String>) -> [Int: String] {
        guard let id = schedule.group(matching: group)?.id else { return [:] }
        var result: [Int: String] = [:]
        for lesson in schedule.applyingShortenedDates(shortenedDates).lessons(for: id) where lesson.isLunch {
            guard result[lesson.day] == nil, let start = lesson.start, let end = lesson.end else { continue }
            result[lesson.day] = "\(SchoolDate.time(start))–\(SchoolDate.time(end))"
        }
        return result
    }
    static func next(schedule: SchoolSchedule, groupID: String, now: Date) -> SchoolLesson? {
        let all = schedule.lessons(for: groupID).filter { !$0.isLunch && $0.change?.cancelled != true }
        if schedule.week.until <= now { return all.first }
        return all.filter { ($0.start ?? .distantPast) > now }
            .min { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
    }
    static func day(schedule: SchoolSchedule, groupID: String, now: Date) -> Int {
        let target = displayDate(now)
        if schedule.week.contains(target) { return SchoolDate.day(target) }
        // Next week is not published or loaded yet: stay on today.
        if schedule.week.contains(now), SchoolDate.day(now) < 5 { return SchoolDate.day(now) }
        return next(schedule: schedule, groupID: groupID, now: now)?.day
            ?? schedule.lessons(for: groupID).first(where: { !$0.isLunch })?.day ?? 0
    }
    static func rows(schedule: SchoolSchedule, groupID: String, now: Date) -> [SchoolLesson] {
        schedule.lessons(for: groupID, day: day(schedule: schedule, groupID: groupID, now: now)).filter { !$0.isLunch }
    }
    static func columns(_ rows: [SchoolLesson]) -> (left: [SchoolLesson], right: [SchoolLesson]) {
        let half = (rows.count + 1) / 2
        return (Array(rows.prefix(half)), Array(rows.dropFirst(half)))
    }
    /// Consecutive periods of the same lesson as one row: four periods of one subject become 09:10–12:20.
    static func merged(_ lessons: [SchoolLesson]) -> [SchoolLesson] {
        var rows: [SchoolLesson] = []
        for lesson in lessons.sorted(by: { $0.period < $1.period }) {
            if let prev = rows.last, prev.period + prev.durationPeriods == lesson.period,
               prev.subject == lesson.subject, prev.room == lesson.room, prev.subgroup == lesson.subgroup,
               prev.change == lesson.change {
                var joined = SchoolLesson(id: prev.id, groupID: prev.groupID, day: prev.day, period: prev.period,
                                          durationPeriods: prev.durationPeriods + lesson.durationPeriods,
                                          subject: prev.subject, teacher: prev.teacher, room: prev.room,
                                          subgroup: prev.subgroup, start: prev.start, end: lesson.end ?? prev.end)
                joined.change = prev.change
                rows[rows.count - 1] = joined
            } else {
                rows.append(lesson)
            }
        }
        return rows
    }
    /// One day of the week table: periods 1…`periods`, each either free or the start of a block
    /// that covers `span` periods. Parallel subgroup lessons share one block.
    /// shortcut: a lesson that starts inside another block is left out; split blocks if EduPage ever overlaps them.
    static func weekSlots(_ lessons: [SchoolLesson], periods: Int) -> [WeekSlot] {
        let blocks = merged(lessons)
        var slots: [WeekSlot] = [], period = 1
        while period <= periods {
            let starting = blocks.filter { $0.period == period }
            let span = min(starting.map(\.durationPeriods).max() ?? 1, periods - period + 1)
            slots.append(WeekSlot(start: period, span: span, lessons: starting))
            period += span
        }
        return slots
    }
    /// Adds the day's lunch ("12:30–13:10") as a row in its place by time.
    static func withLunch(_ rows: [SchoolLesson], lunch: String?, on date: Date) -> [SchoolLesson] {
        guard let parts = lunch?.components(separatedBy: "–"), parts.count == 2, let first = rows.first,
              let start = SchoolDate.at(parts[0], on: date) else { return rows }
        let row = SchoolLesson(id: "lunch-\(first.day)", groupID: first.groupID, day: first.day, period: 0, durationPeriods: 1,
                               subject: "Pusdienas", teacher: "", room: "", subgroup: "",
                               start: start, end: SchoolDate.at(parts[1], on: date))
        var result = rows
        result.insert(row, at: rows.firstIndex { ($0.start ?? .distantFuture) >= start } ?? rows.count)
        return result
    }
    static func periodNumbers(_ rows: [SchoolLesson]) -> [Int] {
        guard let last = rows.filter({ !$0.isLunch }).map(\.period).max(), last > 0 else { return [] }
        return Array(1...last)
    }

}

struct WeekSlot: Identifiable {
    let start: Int
    let span: Int
    /// Empty when the period is free.
    let lessons: [SchoolLesson]
    var id: Int { start }
}

extension SchoolLesson {
    var isLunch: Bool { Self.isLunchName(subject) }
    static func isLunchName(_ subject: String) -> Bool {
        let name = subject.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "lv_LV"))
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return ["pusdienas", "pusd", "pusdienu partraukums"].contains(name)
    }
}
