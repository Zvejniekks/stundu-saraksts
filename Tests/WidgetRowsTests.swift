import XCTest
@testable import TimetableCore

/// The day widget: repeated periods as one row, lunch placed by time.
final class WidgetRowsTests: XCTestCase {
    private let tuesday = SchoolDate.iso("2026-12-08")!
    private func lesson(_ period: Int, _ subject: String, _ start: String, _ end: String, room: String = "307.") -> SchoolLesson {
        SchoolLesson(id: "p\(period)", groupID: "-257", day: 1, period: period, durationPeriods: 1, subject: subject,
                     teacher: "", room: room, subgroup: "", start: SchoolDate.at(start, on: tuesday), end: SchoolDate.at(end, on: tuesday))
    }
    /// Tuesday 08.12.2026 from the screenshot: 4 × Iniciatīva, 2 × Matemātika, 2 × Programmas koda rakstīšana.
    private var day: [SchoolLesson] {
        [lesson(2, "Iniciatīva un uzņēmējdarb. (1.l.)", "09:10", "09:50"), lesson(3, "Iniciatīva un uzņēmējdarb. (1.l.)", "10:00", "10:40"),
         lesson(4, "Iniciatīva un uzņēmējdarb. (1.l.)", "10:50", "11:30"), lesson(5, "Iniciatīva un uzņēmējdarb. (1.l.)", "11:40", "12:20"),
         lesson(7, "Matemātikas speciālā kurss", "13:20", "14:00", room: "223."), lesson(8, "Matemātikas speciālā kurss", "14:10", "14:50", room: "223."),
         lesson(9, "Programmas koda rakstīšana", "15:00", "15:40", room: "202."), lesson(10, "Programmas koda rakstīšana", "15:50", "16:30", room: "202.")]
    }

    func testRepeatedPeriodsBecomeOneRow() {
        let rows = WidgetSelection.merged(day)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0].durationPeriods, 4)
        XCTAssertEqual(rows[0].time, "09:10–12:20")
        XCTAssertEqual(rows[1].time, "13:20–14:50")
        XCTAssertEqual(rows[2].time, "15:00–16:30")
    }
    func testDifferentRoomOrChangeIsNotMerged() {
        var changed = lesson(3, "Iniciatīva un uzņēmējdarb. (1.l.)", "10:00", "10:40")
        changed.change = LessonChange(text: "x", cancelled: false, previousSubject: nil, previousTeacher: nil, previousRoom: "104.")
        XCTAssertEqual(WidgetSelection.merged([lesson(2, "A", "09:10", "09:50"), changed]).count, 2)
        XCTAssertEqual(WidgetSelection.merged([lesson(2, "A", "09:10", "09:50"), lesson(3, "A", "10:00", "10:40", room: "1.")]).count, 2)
        XCTAssertEqual(WidgetSelection.merged([lesson(2, "A", "09:10", "09:50"), lesson(4, "A", "10:50", "11:30")]).count, 2, "a free period splits rows")
    }
    func testWeekTableLeavesFreePeriodsEmpty() {
        let slots = WidgetSelection.weekSlots(day, periods: 10)
        XCTAssertEqual(slots.map(\.start), [1, 2, 6, 7, 9])
        XCTAssertEqual(slots.map(\.span), [1, 4, 1, 2, 2])
        XCTAssertTrue(slots[0].lessons.isEmpty, "period 1 is free")
        XCTAssertTrue(slots[2].lessons.isEmpty, "period 6 is free")
        XCTAssertEqual(slots[1].lessons.first?.subject, "Iniciatīva un uzņēmējdarb. (1.l.)")
    }
    func testWeekTableKeepsParallelSubgroupsTogether() {
        let other = SchoolLesson(id: "b", groupID: "-257", day: 1, period: 2, durationPeriods: 1, subject: "Sports",
                                 teacher: "", room: "303.", subgroup: "2. grupa", start: nil, end: nil)
        let slots = WidgetSelection.weekSlots([lesson(2, "Fizika", "09:10", "09:50"), other], periods: 3)
        XCTAssertEqual(slots.map(\.start), [1, 2, 3])
        XCTAssertEqual(slots[1].lessons.count, 2)
    }
    func testLunchGoesBetweenLessonsByTime() {
        let rows = WidgetSelection.withLunch(WidgetSelection.merged(day), lunch: "12:30–13:10", on: tuesday)
        XCTAssertEqual(rows.map(\.subject).count, 4)
        XCTAssertTrue(rows[1].isLunch)
        XCTAssertEqual(rows[1].time, "12:30–13:10")
        XCTAssertEqual(WidgetSelection.withLunch(day, lunch: nil, on: tuesday).count, day.count)
        XCTAssertEqual(WidgetSelection.withLunch([], lunch: "12:30–13:10", on: tuesday).count, 0)
    }
}
