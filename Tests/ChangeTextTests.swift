import XCTest
@testable import TimetableCore

/// Change lines from the real EduPage page (Tests/Fixtures/substitutions-2026-11-05.html) in plain words.
final class ChangeTextTests: XCTestCase {
    func testSubjectTeacherAndRoomChange() {
        let text = "(Iniciatīva un uzņēmējdarb. (1.l.)) ➔ Programmas izstrādes process - Aizvietošana: (Kobiaka Ilze) ➔ Uškāns Kaspars, Mainīt kabinetu: (104.) ➔ V115., Priekšmeta maiņa"
        XCTAssertEqual(SubstitutionEntry.summary(text),
                       "Iniciatīva un uzņēmējdarb. (1.l.) → Programmas izstrādes process, Kobiaka Ilze → Uškāns Kaspars, kab. 104. → V115.")
    }
    func testRoomOnlyChangeKeepsSubject() {
        let text = "Lokšņu liekšana un ciršana - Skolotājs: Beriņš Roberts, Mainīt kabinetu: (225.) ➔ Metālapstr. lab., Kabinetas maiņa"
        XCTAssertEqual(SubstitutionEntry.summary(text), "Lokšņu liekšana un ciršana, kab. 225. → Metālapstr. lab.")
    }
    func testCancelledLesson() {
        let text = "Noliktavu darbība un kravu uzglabāšana - (Brigmane Rūta), (224.), stunda nenotiek"
        XCTAssertEqual(SubstitutionEntry.summary(text), "Noliktavu darbība un kravu uzglabāšana nenotiek")
    }
    func testHalfGroupCancelledKeepsWhichHalf() {
        let text = "Sociālās zin. un vēsture - Skolotājs: Šamšele Agita, 2.pusgr. stunda notiek; 1.pusgr. stunda nenotiek"
        XCTAssertEqual(SubstitutionEntry.summary(text), "Sociālās zin. un vēsture: 2.pusgr. stunda notiek; 1.pusgr. stunda nenotiek")
    }
    func testAddedLessonWithDashInSubject() {
        let text = "2.grupa: Svešval. I (B2) - angļu val. - Added, Skolotājs: Sorochynska Olha, Kabinets: 310., 2.pusgr. Pievienota mācību stunda"
        XCTAssertEqual(SubstitutionEntry.summary(text), "2.grupa: pievienota Svešval. I (B2) - angļu val., Sorochynska Olha, kab. 310.")
    }

    func testLessonChangedToLunchStrikesTeacherAndRoom() {
        let lesson = SchoolLesson(id: "m", groupID: "-257", day: 0, period: 4, durationPeriods: 1, subject: "Matemātika",
                                  teacher: "Ozola Anna", room: "212.", subgroup: "", start: nil, end: nil)
        let entry = SubstitutionEntry(group: "2.k. 31.grupa", firstPeriod: 4, lastPeriod: 4,
                                      text: "(Matemātika) ➔ Pusdienas - Priekšmeta maiņa", kind: "change")
        let changed = lesson.applying([entry])
        XCTAssertTrue(changed.isLunch)
        XCTAssertEqual(changed.teacher, "")
        XCTAssertEqual(changed.room, "")
        XCTAssertEqual(changed.change?.previousSubject, "Matemātika")
        XCTAssertEqual(changed.change?.previousTeacher, "Ozola Anna")
        XCTAssertEqual(changed.change?.previousRoom, "212.")
    }
    func testUnchangedTeacherIsNotStruck() {
        let lesson = SchoolLesson(id: "l", groupID: "-257", day: 0, period: 6, durationPeriods: 1, subject: "Lokšņu liekšana",
                                  teacher: "Beriņš Roberts", room: "225.", subgroup: "", start: nil, end: nil)
        let entry = SubstitutionEntry(group: "x", firstPeriod: 6, lastPeriod: 6,
                                      text: "Lokšņu liekšana - Skolotājs: Beriņš Roberts, Mainīt kabinetu: (225.) ➔ Metālapstr. lab., Kabinetas maiņa", kind: "change")
        let changed = lesson.applying([entry])
        XCTAssertNil(changed.change?.previousTeacher)
        XCTAssertEqual(changed.change?.previousRoom, "225.")
        XCTAssertEqual(changed.room, "Metālapstr. lab.")
    }

    func testShortNamesForWeekView() {
        XCTAssertEqual(SubjectDisplay.short("Programmas izstrādes process"), "Programmas izst. proc.")
        XCTAssertEqual(SubjectDisplay.short("Iniciatīva un uzņēmējdarb. (1.l.)"), "Iniciatīva un uzņē.")
        XCTAssertEqual(SubjectDisplay.short("Latviešu valoda"), "Latviešu valoda")
        XCTAssertEqual(SubjectDisplay.short("Svešval. I (B2) - angļu val."), "Angļu valoda")
    }

    func testNotificationIdIsStableAndOrderFree() {
        let a = SubstitutionEntry(group: "g", firstPeriod: 1, lastPeriod: 1, text: "A", kind: "change")
        let b = SubstitutionEntry(group: "g", firstPeriod: 2, lastPeriod: 2, text: "B", kind: "change")
        XCTAssertEqual(ChangeAlerts.identifier([a, b], key: "2026-11-05"), ChangeAlerts.identifier([b, a], key: "2026-11-05"))
        XCTAssertNotEqual(ChangeAlerts.identifier([a], key: "2026-11-05"), ChangeAlerts.identifier([a, b], key: "2026-11-05"))
        XCTAssertTrue(ChangeAlerts.identifier([a], key: "2026-11-05").hasPrefix("changes-2026-11-05-"))
    }
    func testNotificationBodyIsReadable() {
        let entry = SubstitutionEntry(group: "g", firstPeriod: 5, lastPeriod: 5,
                                      text: "(Angļu valoda) ➔ Programmēšana - Aizvietošana: (Krastiņa Sanita) ➔ Uškāns Kaspars, Mainīt kabinetu: (213.) ➔ V115.", kind: "change")
        XCTAssertEqual(ChangeAlerts.body([entry]), "5. st.: Angļu valoda → Programmēšana, Krastiņa Sanita → Uškāns Kaspars, kab. 213. → V115.")
    }
    func testDatesToCheckSkipsTodayAfterFive() {
        let tuesday = SchoolDate.iso("2026-09-15")!
        XCTAssertEqual(ChangeAlerts.datesToCheck(now: SchoolDate.at("10:00", on: tuesday)!).count, 2)
        XCTAssertEqual(ChangeAlerts.datesToCheck(now: SchoolDate.at("18:00", on: tuesday)!), [SchoolDate.iso("2026-09-16")!])
    }
}
