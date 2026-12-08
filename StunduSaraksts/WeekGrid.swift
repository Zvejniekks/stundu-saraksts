import SwiftUI

/// The whole week as a table of coloured blocks, like EduPage's printout. Free periods are empty
/// cells, repeated periods one taller block. Days are columns (fits the screen) or rows (scrolls sideways).
struct WeekGrid: View {
    let days: [Int: [SchoolLesson]]
    let monday: Date
    let now: Date
    let daysAsRows: Bool
    let open: (Int) -> Void
    @ScaledMetric(relativeTo: .caption) private var cell: CGFloat = 46
    @ScaledMetric(relativeTo: .caption) private var rowCellWidth: CGFloat = 68
    @ScaledMetric(relativeTo: .caption) private var label: CGFloat = 22
    private let gap: CGFloat = 3
    private let short = ["Pr", "Ot", "Tr", "Ce", "Pk"]

    private var periods: Int {
        days.values.joined().filter { !$0.isLunch }.map { $0.period + $0.durationPeriods - 1 }.max() ?? 0
    }
    private func date(_ day: Int) -> Date { SchoolDate.calendar.date(byAdding: .day, value: day, to: monday)! }
    private func isToday(_ day: Int) -> Bool { SchoolDate.calendar.isDate(date(day), inSameDayAs: now) }
    private func slots(_ day: Int) -> [WeekSlot] { WidgetSelection.weekSlots(days[day] ?? [], periods: periods) }
    /// Length of a block of `span` periods, gaps included.
    private func length(_ span: Int, unit: CGFloat) -> CGFloat { CGFloat(span) * unit + CGFloat(span - 1) * gap }

    var body: some View {
        if daysAsRows {
            ScrollView(.horizontal, showsIndicators: false) { rowsLayout }
        } else {
            columnsLayout
        }
    }

    // MARK: Days as columns

    private var columnsLayout: some View {
        HStack(alignment: .top, spacing: gap) {
            VStack(spacing: gap) {
                Color.clear.frame(height: label)
                ForEach(1...max(periods, 1), id: \.self) { period in
                    Text("\(period)").font(.caption2).foregroundStyle(.secondary).frame(height: cell)
                }
            }.frame(width: label)
            ForEach(0..<5, id: \.self) { day in
                VStack(spacing: gap) {
                    dayLabel(day).frame(height: label)
                    ForEach(slots(day)) { slot in
                        block(slot, day: day).frame(height: length(slot.span, unit: cell))
                    }
                }
                .frame(maxWidth: .infinity)
                .background(isToday(day) ? Theme.blue.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    // MARK: Days as rows

    private var rowsLayout: some View {
        VStack(alignment: .leading, spacing: gap) {
            HStack(spacing: gap) {
                Color.clear.frame(width: label * 1.4)
                ForEach(1...max(periods, 1), id: \.self) { period in
                    Text("\(period)").font(.caption2).foregroundStyle(.secondary).frame(width: rowCellWidth)
                }
            }.frame(height: label)
            ForEach(0..<5, id: \.self) { day in
                HStack(spacing: gap) {
                    dayLabel(day).frame(width: label * 1.4)
                    ForEach(slots(day)) { slot in
                        block(slot, day: day).frame(width: length(slot.span, unit: rowCellWidth))
                    }
                }
                .frame(height: cell + 10)
                .background(isToday(day) ? Theme.blue.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            }
        }.padding(.bottom, 4)
    }

    // MARK: Cells

    private func dayLabel(_ day: Int) -> some View {
        Text(short[day]).font(.caption.weight(isToday(day) ? .bold : .medium))
            .foregroundStyle(isToday(day) ? Theme.blue : Color.secondary)
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel("\(SchoolDate.dayNames[day])\(isToday(day) ? ", šodien" : "")")
    }

    @ViewBuilder private func block(_ slot: WeekSlot, day: Int) -> some View {
        if slot.lessons.isEmpty {
            Color.clear.contentShape(Rectangle())
                .accessibilityElement()
                .accessibilityLabel("\(SchoolDate.dayNames[day]), \(slot.start). stunda brīva")
        } else {
            Button { open(day) } label: {
                HStack(spacing: 2) {
                    ForEach(slot.lessons) { tile($0) }
                }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(SchoolDate.dayNames[day]), " + slot.lessons.map(description).joined(separator: "; "))
            .accessibilityHint("Atvērt dienas skatu")
        }
    }

    private func tile(_ lesson: SchoolLesson) -> some View {
        let cancelled = lesson.change?.cancelled == true
        let current = (lesson.start.map { $0 <= now } ?? false) && (lesson.end.map { $0 > now } ?? false)
        let fill = lesson.isLunch ? Color.secondary.opacity(0.12)
            : SubjectColor.color(for: lesson.subject).opacity(cancelled ? 0.08 : 0.2)
        return Group {
            if lesson.isLunch {
                Image(systemName: "fork.knife").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(SubjectDisplay.short(lesson.subject))
                        .font(.caption2.weight(.semibold)).strikethrough(cancelled)
                        .foregroundStyle(cancelled ? Theme.dimmed : Color.primary)
                        .lineLimit(lesson.durationPeriods > 1 ? 4 : 2).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    Text(cancelled ? "nenotiek" : lesson.room).font(.caption2)
                        .foregroundStyle(lesson.change != nil ? Theme.orange : Color.secondary)
                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .background(fill, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(
            lesson.change != nil ? Theme.orange : (current ? Theme.blue : Color.clear), lineWidth: 2))
    }

    private func description(_ lesson: SchoolLesson) -> String {
        let last = lesson.period + lesson.durationPeriods - 1
        var parts = [lesson.period == last ? "\(lesson.period). stunda" : "\(lesson.period).–\(last). stunda", lesson.subject]
        if lesson.change?.cancelled == true { parts.append("nenotiek") }
        else if lesson.change != nil { parts.append("mainīta") }
        if !lesson.room.isEmpty, lesson.change?.cancelled != true { parts.append("kabinets \(lesson.room)") }
        return parts.joined(separator: ", ")
    }
}
