import SwiftUI
import WidgetKit

@MainActor
final class ScheduleModel: ObservableObject {
    @Published var schedule: SchoolSchedule?
    @Published var weeks: [PublishedWeek]
    @Published var busy = false
    @Published var error: String?
    /// Set when the last refresh could not reach EduPage and saved data is shown instead.
    @Published private(set) var offlineSince: Date?
    @Published private(set) var displayed: SchoolSchedule?
    @Published private(set) var currentGroup: SchoolGroup?
    @Published private(set) var days: [Int: [SchoolLesson]] = [:]
    @Published private(set) var periods: [String: [LessonPeriod]] = [:]
    @Published private(set) var changes: [String: SubstitutionDay]
    @Published private(set) var changesFailed = false
    var pickedWeekID: String?
    private var lastPrepare: (group: String, shortened: Set<String>)?
    private var running: Task<Void, Never>?

    init() {
        if SampleData.isUITesting {
            let sample = SampleData.schedule()
            schedule = sample
            weeks = [sample.week]
            changes = SampleData.changes(for: sample)
        } else {
            schedule = ScheduleCache.read()
            weeks = OfflineStore.readWeeks()
            changes = SubstitutionCache.read()
        }
    }

    /// Changes are published per day; load all five days of the visible week.
    func loadChanges(for week: PublishedWeek) async {
        let loaded = await EduPageClient().substitutions(for: week)
        changes.merge(loaded) { $1 }
        changesFailed = loaded.count < 5
        SubstitutionCache.save(loaded)
        if let last = lastPrepare { prepare(group: last.group, shortenedDates: last.shortened) }
    }

    // Rebuild on data/group/settings changes only, never when a day button is tapped.
    func prepare(group: String, shortenedDates: Set<String>) {
        lastPrepare = (group, shortenedDates)
        guard let source = schedule else {
            displayed = nil; currentGroup = nil; days = [:]; periods = [:]; return
        }
        let selected = source.group(matching: group)
        let own = selected.map { source.lessons(for: $0.id) } ?? []
        let filtered = SchoolSchedule(week: source.week, groups: source.groups, lessons: own, fetchedAt: source.fetchedAt)
            .applyingShortenedDates(shortenedDates)
        var slots: [String: [LessonPeriod]] = [:]
        var cards: [SchoolLesson] = []
        for lesson in filtered.lessons {
            let date = SchoolDate.calendar.date(byAdding: .day, value: lesson.day, to: SchoolDate.monday(source.week.from))!
            let shortened = shortenedDates.contains(BellTimes.dateKey(date))
            let parts = lesson.splitPeriods(on: date, shortened: shortened)
            let dayChanges = changes[SchoolDate.dateKey(date)]?.entries(for: selected) ?? []
            for part in parts.map({ $0.applying(dayChanges) }) {
                cards.append(part)
                slots[part.id] = part.periodTimes(on: date, shortened: shortened)
            }
        }
        currentGroup = selected
        displayed = filtered
        days = Dictionary(grouping: cards.sorted { ($0.day, $0.period, $0.id) < ($1.day, $1.period, $1.id) }, by: \.day)
        periods = slots
    }

    /// SwiftUI cancels `.refreshable`/`.task` work when the view redraws or the app goes to the
    /// background, which made URLSession fail with "cancelled". The load runs in its own task,
    /// so callers can stop waiting without stopping the download.
    func refresh(week: PublishedWeek? = nil) async {
        guard !SampleData.isUITesting else { return }
        if let running = running {
            await running.value
            if week == nil { return }
        }
        let task = Task { await self.load(week: week) }
        running = task
        await task.value
        if running == task { running = nil }
    }

    private func load(week: PublishedWeek?) async {
        busy = true; error = nil
        defer { busy = false }
        do {
            let client = EduPageClient()
            let available = try await client.weeks()
            weeks = available
            OfflineStore.saveWeeks(available)
            let current = WidgetSelection.week(from: available, on: WidgetSelection.schoolDay(Date()))
            guard let selected = week ?? available.first(where: { $0.id == pickedWeekID }) ?? current else { return }
            let loaded = try await client.schedule(week: selected)
            schedule = loaded
            offlineSince = nil
            if week != nil { pickedWeekID = selected.id }
            OfflineStore.save(loaded)
            // The widget's copy stays the current week, even after browsing another one.
            if selected.id == current?.id {
                do { try ScheduleCache.save(loaded) }
                catch { self.error = "Dati ielādēti, bet tos neizdevās saglabāt bezsaistei." }
            }
            WidgetCenter.shared.reloadAllTimelines()
            await loadChanges(for: selected)
            await ChangeNotifier.check(weeks: available)
            ChangeNotifier.scheduleBackgroundRefresh()
        } catch is CancellationError {
            // Not a real failure; the next refresh loads the data.
        } catch let error as URLError where error.code == .cancelled {
            _ = error
        } catch {
            useSavedData(for: week, after: error)
        }
    }

    /// Weak or no internet: keep working with what was saved, and only show an error
    /// when there is nothing to show at all.
    private func useSavedData(for week: PublishedWeek?, after error: Error) {
        if let week = week, let saved = OfflineStore.schedule(weekID: week.id) {
            schedule = saved
            pickedWeekID = week.id
        }
        if schedule != nil {
            offlineSince = schedule?.fetchedAt
            if week != nil, OfflineStore.schedule(weekID: week!.id) == nil {
                self.error = "Šī nedēļa nav saglabāta bezsaistei. \(ScheduleModel.explain(error))"
            }
        } else {
            self.error = ScheduleModel.explain(error)
        }
    }

    /// A message that says what went wrong and what to do, instead of a raw system error.
    static func explain(_ error: Error) -> String {
        if let error = error as? ScheduleError { return error.localizedDescription }
        guard let url = error as? URLError else {
            return "Neizdevās atjaunot sarakstu: \(error.localizedDescription)"
        }
        switch url.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return "Nav interneta savienojuma. Pievienojies internetam un atjauno sarakstu."
        case .timedOut:
            return "EduPage pārāk ilgi neatbild. Mēģini vēlreiz pēc brīža."
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return "Neizdevās sazināties ar EduPage serveri. Pārbaudi internetu vai mēģini vēlāk."
        case .secureConnectionFailed, .serverCertificateUntrusted:
            return "Drošs savienojums ar EduPage neizdevās (iespējams, publiskais Wi‑Fi prasa pieslēgšanos)."
        default:
            return "Neizdevās atjaunot sarakstu (tīkla kļūda \(url.code.rawValue)). Mēģini vēlreiz."
        }
    }
}

struct ContentView: View {
    @StateObject private var model = ScheduleModel()
    @AppStorage("selectedGroup") private var group = "31"
    @AppStorage("shortenedDates") private var shortenedDates = ""
    @AppStorage(ChangeNotifier.enabledKey) private var notifyChanges = false
    @AppStorage(ChangeNotifier.newWeekKey) private var notifyNewWeek = false
    @AppStorage("showWholeWeek") private var wholeWeek = false
    @AppStorage("weekAsGrid") private var weekAsGrid = false
    @AppStorage("gridDaysAsRows") private var gridDaysAsRows = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title3) private var timeColumn: CGFloat = 66
    @ScaledMetric(relativeTo: .caption) private var periodColumn: CGFloat = 44
    @ScaledMetric(relativeTo: .caption) private var startColumn: CGFloat = 42
    @State private var day = SchoolDate.day(WidgetSelection.schoolDay(Date()))
    @State private var openedOn = SchoolDate.dateKey(Date())
    @State private var showGroups = false
    @State private var showSettings = false
    @State private var search = ""
    private let blue = Theme.blue
    private let orange = Theme.orange
    private var surface: Color { Color(.secondarySystemGroupedBackground) }
    private var selected: SchoolGroup? { model.currentGroup }
    private var shortenedSet: Set<String> { Set(shortenedDates.split(separator: ",").map(String.init)) }
    private var schedule: SchoolSchedule? { model.displayed }
    private var selectedDate: Date {
        let monday = SchoolDate.monday(model.schedule?.week.from ?? Date())
        return SchoolDate.calendar.date(byAdding: .day, value: day, to: monday)!
    }
    private var fullDate: String { SchoolDate.full(selectedDate) }
    private var dayTitle: String { SchoolDate.dayNames[day] }
    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (build \(build))"
    }
    private func date(ofDay index: Int) -> Date {
        SchoolDate.calendar.date(byAdding: .day, value: index, to: SchoolDate.monday(selectedDate))!
    }
    private func changes(ofDay index: Int) -> [SubstitutionEntry] {
        model.changes[SchoolDate.dateKey(date(ofDay: index))]?.entries(for: selected) ?? []
    }
    private func lessons(_ index: Int) -> [SchoolLesson] { model.days[index] ?? [] }
    /// Changes that did not land on a lesson card (added lessons, whole-day notes).
    private func looseChanges(_ index: Int) -> [SubstitutionEntry] {
        let texts = Set(lessons(index).compactMap { $0.change?.text })
        return changes(ofDay: index).filter { !texts.contains($0.text) }
    }
    private func isToday(_ index: Int) -> Bool { SchoolDate.calendar.isDateInToday(date(ofDay: index)) }
    private func isShortened(_ index: Int) -> Bool { shortenedSet.contains(BellTimes.dateKey(date(ofDay: index))) }
    private func periodLabel(_ first: Int, _ last: Int) -> String {
        first == last ? "\(first). stunda" : "\(first).–\(last). stunda"
    }

    var body: some View {
        NavigationStack {
            content
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Stundas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showGroups = true } label: {
                        HStack(spacing: 5) {
                            Text(selected?.short ?? "\(group). grupa").font(.subheadline.weight(.semibold))
                            Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                        }
                    }.disabled(model.schedule == nil)
                        .accessibilityLabel("Grupa: \(selected?.short ?? group)")
                        .accessibilityHint("Mainīt grupu")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { Task { await model.refresh() } } label: {
                        if model.busy { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }.disabled(model.busy).accessibilityLabel(model.busy ? "Ielādē sarakstu" : "Atjaunot sarakstu")
                    Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("Iestatījumi")
                }
            }
            .refreshable { await model.refresh() }
            .task { await model.refresh() }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                let today = SchoolDate.dateKey(Date())
                if today != openedOn {
                    openedOn = today
                    model.pickedWeekID = nil
                    day = SchoolDate.day(WidgetSelection.schoolDay(Date()))
                }
                Task { await model.refresh() }
            }
            .onChange(of: model.schedule?.fetchedAt, initial: true) { _, _ in prepareDays() }
            .onChange(of: model.schedule?.week.id) { _, _ in prepareDays() }
            .onChange(of: group) { _, _ in prepareDays() }
            .onChange(of: shortenedDates) { _, _ in prepareDays() }
            .sheet(isPresented: $showGroups) { groupPicker }
            .sheet(isPresented: $showSettings) { settings }
        }.tint(blue)
    }

    private func prepareDays() { model.prepare(group: group, shortenedDates: shortenedSet) }

    /// Day view: the days are pages, so a sideways swipe moves the day with the finger like
    /// any iOS pager, and vertical scrolling inside a day never changes it.
    @ViewBuilder private var content: some View {
        if let schedule = schedule, !wholeWeek, selected != nil {
            VStack(alignment: .leading, spacing: 12) {
                header(schedule).padding(.horizontal, 16).padding(.top, 8)
                TabView(selection: $day) {
                    ForEach(0..<5, id: \.self) { index in
                        ScrollView {
                            dayPage(index, schedule: schedule).padding(.horizontal, 16).padding(.bottom, 20)
                        }
                        .refreshable { await model.refresh() }
                        .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let schedule = schedule {
                        header(schedule)
                        if selected == nil {
                            ContentUnavailableView("Izvēlies grupu", systemImage: "person.2", description: Text("Šajā nedēļā saglabātā grupa nav atrasta."))
                        } else {
                            weekStylePicker
                            TimelineView(.periodic(from: .now, by: 60)) { context in
                                if weekAsGrid {
                                    WeekGrid(days: model.days, monday: date(ofDay: 0), now: context.date, daysAsRows: gridDaysAsRows) { index in
                                        withAnimation(.easeInOut(duration: 0.2)) { day = index; wholeWeek = false }
                                    }
                                } else {
                                    LazyVStack(spacing: 10) {
                                        ForEach(0..<5, id: \.self) { index in weekDayCard(index, now: context.date) }
                                    }
                                }
                            }
                        }
                        footer(schedule)
                    } else if model.busy {
                        ProgressView("Ielādē sarakstu…").frame(maxWidth: .infinity).padding(.vertical, 48)
                    } else {
                        ContentUnavailableView("Saraksts vēl nav ielādēts", systemImage: "calendar", description: Text("Pārbaudi internetu un atjauno sarakstu."))
                    }
                }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 20)
            }
            .refreshable { await model.refresh() }
        }
    }

    @ViewBuilder private func header(_ schedule: SchoolSchedule) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let since = model.offlineSince {
                offlineBanner(since)
            }
            if let error = model.error {
                Label(error, systemImage: "wifi.exclamationmark")
                    .font(.footnote).foregroundStyle(orange).padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(surface, in: RoundedRectangle(cornerRadius: 20))
            }
            weekPicker(schedule)
            Picker("Skats", selection: $wholeWeek) {
                Text("Diena").tag(false)
                Text("Visa nedēļa").tag(true)
            }.pickerStyle(.segmented)
            if !wholeWeek { dayPicker }
        }
    }

    /// List or table for the whole week; the table can show days as columns or as rows.
    private var weekStylePicker: some View {
        HStack(spacing: 8) {
            Picker("Nedēļas izskats", selection: $weekAsGrid) {
                Text("Saraksts").tag(false)
                Text("Tabula").tag(true)
            }.pickerStyle(.segmented)
            if weekAsGrid {
                Button { withAnimation(.easeInOut(duration: 0.2)) { gridDaysAsRows.toggle() } } label: {
                    Image(systemName: gridDaysAsRows ? "rectangle.split.3x1" : "rectangle.split.1x2")
                        .frame(minWidth: 44, minHeight: 32)
                }
                .accessibilityLabel(gridDaysAsRows ? "Rādīt dienas kolonnās" : "Rādīt dienas rindās")
            }
        }
    }

    private func dayPage(_ index: Int, schedule: SchoolSchedule) -> some View {
        let lessons = self.lessons(index)
        let loose = looseChanges(index)
        return VStack(alignment: .leading, spacing: 16) {
            if !loose.isEmpty { changesCard(loose) }
            if lessons.isEmpty {
                ContentUnavailableView("Brīva diena.", systemImage: "sun.max", description: Text("Šajā sarakstā šai dienai nav stundu."))
            } else {
                daySummary(index)
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    LazyVStack(spacing: 8) {
                        nowBanner(index, now: context.date)
                        ForEach(lessons) { lesson in
                            lessonCard(lesson, now: context.date, today: isToday(index))
                        }
                    }
                }
            }
            footer(schedule)
        }
    }

    /// "old → new" for each changed field, old values struck through. Short names for the week view.
    private func changeParts(_ change: LessonChange, lesson: SchoolLesson, short: Bool) -> [Text] {
        let name: (String) -> String = short ? SubjectDisplay.short : { $0 }
        func pair(_ old: String, _ new: String, prefix: String = "") -> Text {
            let was = Text(prefix) + Text(old).strikethrough().foregroundStyle(.secondary)
            return new.isEmpty ? was : was + Text(" → \(new)")
        }
        var parts: [Text] = []
        if let old = change.previousSubject { parts.append(pair(name(old), name(lesson.subject))) }
        if let old = change.previousTeacher { parts.append(pair(old, lesson.teacher)) }
        if let old = change.previousRoom { parts.append(pair(old, lesson.room, prefix: "kab. ")) }
        return parts
    }

    private func offlineBanner(_ since: Date) -> some View {
        let when = SchoolDate.calendar.isDateInToday(since)
            ? "šodien plkst. \(SchoolDate.time(since))"
            : "\(SchoolDate.short(since)) plkst. \(SchoolDate.time(since))"
        return Label {
            VStack(alignment: .leading, spacing: 2) {
                Text("Bezsaistē").font(.subheadline.weight(.semibold))
                Text("Rādīti saglabātie dati no \(when). Pavelc uz leju, lai mēģinātu vēlreiz.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "wifi.slash").foregroundStyle(orange)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(surface, in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }

    private func weekPicker(_ schedule: SchoolSchedule) -> some View {
        let range = "\(SchoolDate.short(schedule.week.from))–\(SchoolDate.short(schedule.week.until.addingTimeInterval(-1)))"
        let saved = OfflineStore.savedWeekIDs()
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                weekTitle
                Spacer(minLength: 4)
                weekMenu(range, saved: saved)
            }
            VStack(alignment: .leading, spacing: 8) {
                weekTitle
                weekMenu(range, saved: saved)
            }
        }
    }

    private var weekTitle: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(wholeWeek ? "Visa nedēļa" : dayTitle).font(.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 6) {
                if wholeWeek {
                    let total = (0..<5).reduce(0) { $0 + changes(ofDay: $1).count }
                    Text(total == 0 ? "Bez izmaiņām" : "\(total) \(total == 1 ? "izmaiņa" : "izmaiņas")")
                        .foregroundStyle(total == 0 ? Color.secondary : orange)
                } else {
                    Text(fullDate).foregroundStyle(.secondary)
                    if isToday(day) { Text("· Šodien").foregroundStyle(blue) }
                }
            }.font(.subheadline.weight(.medium))
        }
        .accessibilityElement(children: .combine)
    }

    private func weekMenu(_ range: String, saved: Set<String>) -> some View {
        Menu {
            ForEach(model.weeks) { week in
                Button { Task { await model.refresh(week: week) } } label: {
                    if model.offlineSince != nil && !saved.contains(week.id) {
                        Text("\(week.title) (nav saglabāta)")
                    } else {
                        Text(week.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(range)
                Image(systemName: "chevron.down").font(.caption2)
            }.font(.caption.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 10)
                .background(surface, in: Capsule())
                .contentShape(Capsule())
        }.disabled(model.busy || model.weeks.isEmpty)
            .accessibilityLabel("Nedēļa \(range)")
            .accessibilityHint("Izvēlēties citu nedēļu")
    }

    private var dayPicker: some View {
        Group {
            if typeSize.isAccessibilitySize {
                // Very large text: the five days scroll sideways instead of shrinking the text.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(0..<5, id: \.self) { index in dayButton(index).frame(minWidth: 96) }
                    }
                }
            } else {
                HStack(spacing: 6) {
                    ForEach(0..<5, id: \.self) { index in dayButton(index) }
                }
            }
        }
    }

    private func dayButton(_ index: Int) -> some View {
        let date = SchoolDate.calendar.date(byAdding: .day, value: index, to: SchoolDate.monday(selectedDate))!
        let today = SchoolDate.calendar.isDateInToday(date)
        let hasChanges = !changes(ofDay: index).isEmpty
        return Button { withAnimation(.easeInOut(duration: 0.18)) { day = index } } label: {
            VStack(spacing: 4) {
                Text(["Pr", "Ot", "Tr", "Ce", "Pk"][index]).font(.caption.weight(.medium))
                Text("\(SchoolDate.calendar.component(.day, from: date))").font(.title3.weight(.semibold))
                    .foregroundStyle(day != index && today ? blue : (day == index ? Color.white : Color.primary))
                Circle().fill(hasChanges ? (day == index ? Color.white : orange) : Color.clear)
                    .frame(width: 6, height: 6)
            }
            .frame(maxWidth: .infinity, minHeight: 44).padding(.top, 10).padding(.bottom, 6)
            .background(day == index ? Theme.blueFill : surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(today && day != index ? blue.opacity(0.6) : .clear, lineWidth: 1.5))
            .foregroundStyle(day == index ? Color.white : Color.primary)
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(.plain)
            .accessibilityLabel("\(SchoolDate.dayNames[index]), \(SchoolDate.full(date))\(today ? ", šodien" : "")\(hasChanges ? ", ir izmaiņas" : "")")
            .accessibilityAddTraits(day == index ? .isSelected : [])
    }

    private func daySummary(_ index: Int) -> some View {
        let lessons = self.lessons(index)
        let real = lessons.filter { !$0.isLunch }
        let changed = lessons.filter { $0.change != nil }.count
        let end = real.filter { $0.change?.cancelled != true }.compactMap(\.end).max()
        return HStack(spacing: 8) {
            Text("\(real.count) \(real.count == 1 ? "stunda" : "stundas")").font(.subheadline.weight(.semibold))
            if changed > 0 {
                Label("\(changed) \(changed == 1 ? "mainīta" : "mainītas")", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption.weight(.semibold)).foregroundStyle(orange)
                    .padding(.horizontal, 7).padding(.vertical, 2).background(orange.opacity(0.14), in: Capsule())
            }
            if isShortened(index) { Text("Saīsinātā diena").font(.caption).foregroundStyle(blue) }
            Spacer(minLength: 0)
            if let end = end {
                Text("Līdz \(SchoolDate.time(end))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func lessonDescription(_ lesson: SchoolLesson, periodText: String, active: Bool) -> String {
        var parts = [periodLabel(lesson.period, lesson.period + lesson.durationPeriods - 1)]
        if let start = lesson.start, let end = lesson.end {
            parts.append("no \(SchoolDate.time(start)) līdz \(SchoolDate.time(end))")
        }
        if active { parts.append("notiek tagad") }
        parts.append(lesson.subject)
        if let change = lesson.change {
            if change.cancelled { parts.append("stunda nenotiek") }
            if let old = change.previousSubject { parts.append("mainīta, bija \(old)") }
        }
        if !lesson.teacher.isEmpty {
            parts.append("skolotājs \(lesson.teacher)" + (lesson.change?.previousTeacher.map { ", bija \($0)" } ?? ""))
        } else if let old = lesson.change?.previousTeacher {
            parts.append("bez skolotāja, bija \(old)")
        }
        if !lesson.room.isEmpty {
            parts.append("kabinets \(lesson.room)" + (lesson.change?.previousRoom.map { ", bija \($0)" } ?? ""))
        } else if let old = lesson.change?.previousRoom {
            parts.append("bez kabineta, bija \(old)")
        }
        if !lesson.subgroup.isEmpty { parts.append(lesson.subgroup) }
        if let change = lesson.change, !change.cancelled, change.previousSubject == nil,
           change.previousTeacher == nil, change.previousRoom == nil {
            parts.append("izmaiņa: \(change.summary)")
        }
        return parts.joined(separator: ", ")
    }

    private func lessonCard(_ lesson: SchoolLesson, now: Date, today: Bool) -> some View {
        let slots = model.periods[lesson.id] ?? []
        let active = slots.isEmpty
            ? (lesson.start.map { $0 <= now } == true && lesson.end.map { $0 > now } == true)
            : slots.contains { $0.contains(now) }
        let inBreak = !active && lesson.start.map { $0 <= now } == true && lesson.end.map { $0 > now } == true
        let periodText = lesson.durationPeriods > 1 ? "\(lesson.period)–\(lesson.period + lesson.durationPeriods - 1)" : "\(lesson.period)"
        let changed = lesson.change
        let cancelled = changed?.cancelled == true
        let accent = changed != nil ? orange : SubjectColor.color(for: lesson.subject)
        let dim = cancelled || (lesson.end.map { $0 < now } == true && today)
        let blue = dim ? Theme.dimmed : self.blue
        let orange = dim ? Theme.dimmed : self.orange
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                             : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
        return layout {
            Group {
                if stacked {
                    Text("\(lesson.start.map(SchoolDate.time) ?? "—")–\(lesson.end.map(SchoolDate.time) ?? "—")")
                        .font(.title3.weight(.semibold)).monospacedDigit()
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(lesson.start.map(SchoolDate.time) ?? "—")
                            .font(.title3.weight(.semibold)).monospacedDigit()
                        Text(lesson.end.map(SchoolDate.time) ?? "—")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        if active { Circle().fill(blue).frame(width: 6, height: 6).padding(.top, 8) }
                    }.frame(width: timeColumn, alignment: .leading)
                }
            }.foregroundStyle(dim ? Theme.dimmed : Color.primary)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(active ? "TAGAD · \(periodText). STUNDA" : (inBreak ? "STARPBRĪDIS" : "\(periodText). STUNDA"))
                        .font(.caption2.weight(.semibold)).tracking(1)
                        .foregroundStyle(active ? blue : Color.secondary)
                    if let changed = changed {
                        Text(changed.cancelled ? "NENOTIEK" : "IZMAIŅA")
                            .font(.caption2.weight(.bold)).tracking(0.8)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(orange.opacity(0.16), in: Capsule()).foregroundStyle(orange)
                    }
                }
                Text(lesson.subject).font(.title3.weight(.semibold))
                    .strikethrough(cancelled)
                    .foregroundStyle(dim ? Theme.dimmed : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let changed = changed, !changed.cancelled {
                    // What changed into what, one field per line.
                    let parts = changeParts(changed, lesson: lesson, short: false)
                    VStack(alignment: .leading, spacing: 4) {
                        if parts.isEmpty {
                            Text(changed.summary)
                        } else {
                            ForEach(parts.indices, id: \.self) { parts[$0] }
                        }
                    }
                    .font(.caption).foregroundStyle(dim ? Theme.dimmed : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                }
                if !lesson.teacher.isEmpty {
                    Text(lesson.teacher).font(.caption)
                        .foregroundStyle(changed?.previousTeacher != nil ? orange : Color.secondary)
                }
                HStack(spacing: 8) {
                    if !lesson.room.isEmpty {
                        let moved = changed?.previousRoom != nil
                        Label(lesson.room, systemImage: "door.left.hand.open")
                            .font(.caption.weight(.semibold)).foregroundStyle(moved ? orange : blue)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background((moved ? orange : blue).opacity(0.1), in: Capsule())
                    }
                    if !lesson.subgroup.isEmpty {
                        Text(lesson.subgroup).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if lesson.start == nil || lesson.end == nil {
                    Text("Precizē laiku skolas sarakstā.").font(.caption).foregroundStyle(orange)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 14).padding(.leading, 20).padding(.trailing, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2).fill(accent).frame(width: 4).padding(.vertical, 14).padding(.leading, 8)
                .opacity(dim ? 0.4 : 1)
        }
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(active ? blue.opacity(0.6) : Color.clear, lineWidth: 1.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lessonDescription(lesson, periodText: periodText, active: active))
    }

    /// Consecutive periods of the same lesson shown as one row ("1.–2.").
    private struct WeekRow: Identifiable {
        let id: String
        let first: Int, last: Int
        let start: Date?, end: Date?
        let lesson: SchoolLesson
    }
    private func weekRows(_ day: Int) -> [WeekRow] {
        var rows: [WeekRow] = []
        for lesson in model.days[day] ?? [] {
            if let prev = rows.last, prev.last + 1 == lesson.period, prev.lesson.subject == lesson.subject,
               prev.lesson.room == lesson.room, prev.lesson.subgroup == lesson.subgroup, prev.lesson.change == lesson.change {
                rows[rows.count - 1] = WeekRow(id: prev.id, first: prev.first, last: lesson.period,
                                               start: prev.start, end: lesson.end ?? prev.end, lesson: prev.lesson)
            } else {
                rows.append(WeekRow(id: lesson.id, first: lesson.period, last: lesson.period,
                                    start: lesson.start, end: lesson.end, lesson: lesson))
            }
        }
        return rows
    }

    private func weekRowDescription(_ row: WeekRow, current: Bool) -> String {
        let lesson = row.lesson
        var parts = [periodLabel(row.first, row.last)]
        if let start = row.start { parts.append("plkst. \(SchoolDate.time(start))") }
        if current { parts.append("notiek tagad") }
        parts.append(lesson.subject)
        if lesson.change?.cancelled == true { parts.append("nenotiek") }
        else {
            if lesson.change != nil { parts.append("mainīta") }
            if !lesson.room.isEmpty { parts.append("kabinets \(lesson.room)") }
        }
        return parts.joined(separator: ", ")
    }

    private func weekDayCard(_ index: Int, now: Date) -> some View {
        let date = date(ofDay: index)
        let today = SchoolDate.calendar.isDate(date, inSameDayAs: now)
        let rows = weekRows(index)
        let changeCount = changes(ofDay: index).count
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { day = index; wholeWeek = false }
            } label: {
                HStack(spacing: 6) {
                    Text(SchoolDate.dayNames[index]).font(.headline).foregroundStyle(today ? blue : Color.primary)
                    Text(SchoolDate.short(date)).font(.subheadline).foregroundStyle(.secondary)
                    if today { Text("Šodien").font(.caption.weight(.semibold)).foregroundStyle(blue) }
                    if changeCount > 0 {
                        Label("\(changeCount)", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption.weight(.semibold)).foregroundStyle(orange)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(orange.opacity(0.14), in: Capsule())
                    }
                    Spacer(minLength: 0)
                    let held = rows.filter { !$0.lesson.isLunch && $0.lesson.change?.cancelled != true }
                    if let start = held.compactMap(\.start).min(), let end = held.compactMap(\.end).max() {
                        Text("\(SchoolDate.time(start))–\(SchoolDate.time(end))")
                            .font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(SchoolDate.dayNames[index]), \(SchoolDate.full(date))\(today ? ", šodien" : "")\(changeCount > 0 ? ", \(changeCount) izmaiņas" : "")")
                .accessibilityHint("Atvērt dienas skatu")
                .accessibilityAddTraits(.isHeader)
            if rows.isEmpty {
                Text("Nav stundu").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                    if i > 0, row.first > rows[i - 1].last + 1 {
                        freeRow(after: rows[i - 1], before: row)
                    }
                    if row.lesson.isLunch {
                        lunchRow(row)
                    } else {
                        weekLessonRow(row, today: today, now: now)
                    }
                }
            }
        }
        .padding(14)
        .background(surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(today ? blue.opacity(0.6) : Color.clear, lineWidth: 1.5))
    }

    /// One short line per lesson; a changed lesson gets a second line with "old → new".
    private func weekLessonRow(_ row: WeekRow, today: Bool, now: Date) -> some View {
        let lesson = row.lesson
        let cancelled = lesson.change?.cancelled == true
        let current = today && (row.start.map { $0 <= now } ?? false) && (row.end.map { $0 > now } ?? false)
        let past = today && (row.end.map { $0 <= now } ?? false)
        let orange = past || cancelled ? Theme.dimmed : self.orange
        let parts = lesson.change.map { cancelled ? [] : changeParts($0, lesson: lesson, short: true) } ?? []
        let stacked = typeSize.isAccessibilitySize
        let rowLayout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return VStack(alignment: .leading, spacing: 2) {
            rowLayout {
                Text(row.first == row.last ? "\(row.first)." : "\(row.first).–\(row.last).")
                    .font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: stacked ? nil : periodColumn, alignment: .leading)
                Text(row.start.map(SchoolDate.time) ?? "—")
                    .font(.caption.weight(.medium)).monospacedDigit()
                    .foregroundStyle(current ? blue : Color.secondary)
                    .frame(width: stacked ? nil : startColumn, alignment: .leading)
                if lesson.change != nil {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.caption2).foregroundStyle(orange)
                }
                Text(stacked ? SubjectDisplay.name(lesson.subject) : SubjectDisplay.short(lesson.subject))
                    .font(.subheadline.weight(current ? .semibold : .regular))
                    .strikethrough(cancelled)
                    .foregroundStyle(lesson.change != nil ? orange : (current ? blue : (past ? Theme.dimmed : Color.primary)))
                    .lineLimit(stacked ? nil : 1)
                if !stacked { Spacer(minLength: 4) }
                Text(cancelled ? "nenotiek" : lesson.room).font(.caption)
                    .foregroundStyle(lesson.change != nil ? orange : Color.secondary).lineLimit(1)
            }
            if !parts.isEmpty {
                parts.dropFirst().reduce(parts[0]) { $0 + Text(", ") + $1 }
                    .font(.caption2).foregroundStyle(past ? Theme.dimmed : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, stacked ? 0 : periodColumn + startColumn + 16)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(weekRowDescription(row, current: current))
    }

    /// A gap between lessons, tinted so free time stands out at a glance.
    private func freeRow(after prev: WeekRow, before next: WeekRow) -> some View {
        let first = prev.last + 1, last = next.first - 1
        let periods = first == last ? "\(first)." : "\(first).–\(last)."
        let time = prev.end.flatMap { from in next.start.map { "\(SchoolDate.time(from))–\(SchoolDate.time($0))" } }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(periods).font(.caption.weight(.semibold)).monospacedDigit()
                .frame(width: typeSize.isAccessibilitySize ? nil : periodColumn, alignment: .leading)
            Label("Brīvs", systemImage: "cup.and.saucer.fill").font(.subheadline.weight(.semibold))
            Spacer(minLength: 4)
            if let time = time { Text(time).font(.caption.weight(.medium)).monospacedDigit() }
        }
        .foregroundStyle(Theme.free)
        .padding(.vertical, 5).padding(.horizontal, 6)
        .background(Theme.free.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, -6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Brīvs, \(first == last ? "\(first). stunda" : "\(first).–\(last). stunda")\(time.map { ", \($0)" } ?? "")")
    }

    /// Lunch as a thin divider between lessons, with its time.
    private func lunchRow(_ row: WeekRow) -> some View {
        let change = row.lesson.change
        let time = row.start.flatMap { start in row.end.map { "\(SchoolDate.time(start))–\(SchoolDate.time($0))" } }
        let was = change?.previousSubject.map { " · bija \(SubjectDisplay.short($0))" } ?? ""
        return HStack(spacing: 8) {
            Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1)
            Label("Pusdienas\(time.map { " \($0)" } ?? "")\(was)", systemImage: "fork.knife")
                .monospacedDigit().layoutPriority(1)
            Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1)
        }
        .font(.caption).foregroundStyle(change != nil ? orange : Color.secondary)
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pusdienas\(time.map { ", \($0)" } ?? "")\(change?.previousSubject.map { ", stunda nomainīta, bija \($0)" } ?? "")")
    }

    private func changesCard(_ entries: [SubstitutionEntry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Citas izmaiņas", systemImage: "arrow.triangle.2.circlepath")
                .font(.subheadline.weight(.semibold)).foregroundStyle(orange)
                .accessibilityAddTraits(.isHeader)
            ForEach(entries) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(entry.periodText).font(.caption.weight(.bold)).monospacedDigit()
                        .frame(minWidth: 44, alignment: .leading)
                    Text(entry.summary).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(entry.firstPeriod == nil ? entry.summary : "\(entry.periodText) stunda: \(entry.summary)")
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(orange.opacity(0.4), lineWidth: 1))
    }

    /// "Now" or "next" summary for today, with progress through the current lesson.
    @ViewBuilder private func nowBanner(_ index: Int, now: Date) -> some View {
        if SchoolDate.calendar.isDate(date(ofDay: index), inSameDayAs: now) {
            let timed = lessons(index).filter { $0.start != nil && $0.end != nil && !$0.isLunch && $0.change?.cancelled != true }
            if let current = timed.first(where: { $0.start! <= now && now < $0.end! }) {
                let total = current.end!.timeIntervalSince(current.start!)
                let left = Int(ceil(current.end!.timeIntervalSince(now) / 60))
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Tagad").font(.caption.weight(.semibold)).foregroundStyle(blue)
                        Spacer()
                        Text("vēl \(left) min").font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Text(current.subject).font(.headline).lineLimit(2)
                    ProgressView(value: min(1, max(0, now.timeIntervalSince(current.start!) / total))).tint(blue)
                }
                .padding(14).background(blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Tagad notiek \(current.subject), beigsies pēc \(left) minūtēm")
            } else if let next = timed.first(where: { $0.start! > now }) {
                let mins = Int(ceil(next.start!.timeIntervalSince(now) / 60))
                let when = mins < 60 ? "pēc \(mins) min" : "plkst. \(SchoolDate.time(next.start!))"
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Nākamā").font(.caption.weight(.semibold)).foregroundStyle(blue)
                        Text(next.subject).font(.headline).lineLimit(2)
                    }
                    Spacer()
                    Text(when).font(.subheadline.weight(.semibold)).monospacedDigit()
                }
                .padding(14).background(blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Nākamā stunda: \(next.subject), \(mins < 60 ? "pēc \(mins) minūtēm" : when)")
            } else if let end = timed.compactMap(\.end).max(), end <= now {
                Label("Šodienas stundas beigušās", systemImage: "checkmark.circle")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    .background(surface, in: RoundedRectangle(cornerRadius: 18))
            }
        }
    }

    private func footer(_ schedule: SchoolSchedule) -> some View {
        VStack(spacing: 8) {
            Text("Atjaunots \(SchoolDate.short(schedule.fetchedAt)) plkst. \(SchoolDate.time(schedule.fetchedAt))")
                .font(.caption).foregroundStyle(.secondary)
            if model.changesFailed && model.offlineSince == nil {
                Text("Daļu stundu izmaiņu neizdevās ielādēt; rādītas saglabātās.").font(.caption).foregroundStyle(orange)
                    .multilineTextAlignment(.center)
            }
            Link("Skatīt EduPage ↗", destination: URL(string: "https://valteh.edupage.org/timetable/view.php")!)
                .font(.footnote).padding(.vertical, 10).padding(.horizontal, 16)
                .contentShape(Rectangle())
                .accessibilityLabel("Atvērt EduPage sarakstu pārlūkā")
        }.frame(maxWidth: .infinity).padding(.top, 8)
    }

    private var groupPicker: some View {
        NavigationStack {
            List {
                ForEach((model.schedule?.groups ?? []).filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { item in
                    Button { group = item.short; showGroups = false } label: {
                        HStack {
                            Text(item.name).foregroundStyle(.primary)
                            Spacer()
                            if selected?.id == item.id { Image(systemName: "checkmark.circle.fill").accessibilityHidden(true) }
                        }.padding(.vertical, 6)
                    }
                    .accessibilityAddTraits(selected?.id == item.id ? .isSelected : [])
                }
            }
            .searchable(text: $search, prompt: "Grupas numurs")
            .navigationTitle("Tava grupa")
            .toolbar { Button("Gatavs") { showGroups = false } }
        }.tint(blue)
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Pirmssvētku diena", isOn: Binding(get: { isShortened(day) }, set: { enabled in
                        var dates = shortenedSet
                        let key = BellTimes.dateKey(selectedDate)
                        if enabled { dates.insert(key) } else { dates.remove(key) }
                        shortenedDates = dates.sorted().joined(separator: ",")
                    }))
                } header: { Text("\(dayTitle), \(fullDate)") } footer: {
                    Text("Saīsinātie laiki attiecas tikai uz izvēlēto datumu. Ieslēdz, ja skola šai dienai ir noteikusi pirmssvētku sarakstu.")
                }
                Section {
                    Toggle("Paziņot par stundu izmaiņām", isOn: Binding(get: { notifyChanges }, set: { on in
                        if !on { notifyChanges = false; return }
                        Task {
                            let allowed = await ChangeNotifier.requestPermission()
                            notifyChanges = allowed
                            if allowed {
                                ChangeNotifier.scheduleBackgroundRefresh()
                                await ChangeNotifier.check()
                            }
                        }
                    }))
                    Toggle("Paziņot par jaunu nedēļu", isOn: Binding(get: { notifyNewWeek }, set: { on in
                        if !on { notifyNewWeek = false; return }
                        Task {
                            let allowed = await ChangeNotifier.requestPermission()
                            if allowed { ChangeNotifier.rememberLatestWeek(model.weeks) }
                            notifyNewWeek = allowed
                            if allowed { ChangeNotifier.scheduleBackgroundRefresh() }
                        }
                    }))
                } header: { Text("Paziņojumi") } footer: {
                    Text("Izmaiņas: paziņo par jaunām izmaiņām tavai grupai šodien un nākamajā mācību dienā. Jauna nedēļa: paziņo, kad skola EduPage publicē nākamās nedēļas sarakstu. iOS pats izvēlas, cik bieži pārbaudīt fonā; aplikāciju atverot, pārbaude notiek uzreiz. Ja paziņojumi nenāk, Iestatījumos ieslēdz “Fona atjaunināšana”.")
                }
                Section("Sākuma ekrāna logrīks") {
                    Text("Turi nospiestu sākuma ekrānu un pievieno “Stundu Saraksts”. Grupu izvēlies logrīka iestatījumos.")
                    Text("Ja izmanto pirmssvētku laikus, arī logrīka iestatījumos norādi datumu formātā GGGG-MM-DD. Aplikācijas izvēle uz logrīku automātiski nepāriet.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    LabeledContent("Saglabātās nedēļas", value: "\(OfflineStore.savedWeekIDs().count)")
                } header: { Text("Bezsaiste") } footer: {
                    Text("Atvērtās nedēļas (līdz \(OfflineStore.keptWeeks)) un pēdējo divu nedēļu izmaiņas tiek saglabātas telefonā, lai saraksts strādātu arī bez interneta.")
                }
                Section("Par aplikāciju") {
                    LabeledContent("Versija", value: appVersion)
                }
                Section("Stundu laiki") {
                    Text("Pirmdienām, otrdienām–ceturtdienām un piektdienām ir atsevišķi laiki pēc skolas tabulas. Visi laiki ir pēc Latvijas laika.")
                    Link("Skolas laiku tabula ↗", destination: URL(string: "https://valmierastehnikums.lv/wp-content/uploads/2024/10/MACIBU_STUNDU_LAIKI.pdf-2.pdf")!)
                }
            }
            .navigationTitle("Iestatījumi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Gatavs") { showSettings = false } }
        }.tint(blue)
    }
}
