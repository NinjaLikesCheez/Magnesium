import SwiftUI

struct CalendarStrip: View {
	let mode: ScheduleMode
	@Binding var selected: Date
	let range: Range<Date>
	let days: Set<Date>
	let move: (Date) -> Void
	@Environment(\.calendar) private var calendar
	private var dates: [Date] {
		let start = range.lowerBound
		let count = calendar.dateComponents([.day], from: start, to: range.upperBound).day ?? 0
		return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
	}
	private var offset: Int { (calendar.component(.weekday, from: range.lowerBound) - calendar.firstWeekday + 7) % 7 }
	private func step(_ delta: Int) {
		if let date = calendar.date(byAdding: mode == .week ? .weekOfYear : .month, value: delta, to: selected) {
			move(date)
		}
	}
	var body: some View {
		VStack(spacing: 6) {
			HStack {
				Button("Previous", systemImage: "chevron.left") { step(-1) }.frame(minWidth: 44, minHeight: 44)
				Spacer()
				Text(selected, format: .dateTime.month(.wide).year()).font(.headline)
				Spacer()
				Button("Next", systemImage: "chevron.right") { step(1) }.frame(minWidth: 44, minHeight: 44)
			}.labelStyle(.iconOnly)
			LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 2) {
				ForEach(0..<7, id: \.self) { index in
					Text(calendar.veryShortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + index) % 7])
						.font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
				}
				ForEach(0..<offset, id: \.self) { _ in Color.clear.frame(height: 1) }
				ForEach(dates, id: \.self) { date in
					let active = calendar.isDate(date, inSameDayAs: selected)
					Button {
						selected = date
					} label: {
						VStack(spacing: 2) {
							Text(date, format: .dateTime.day()).font(.body.weight(active ? .bold : .regular))
								.foregroundStyle(active ? Color.white : calendar.isDateInToday(date) ? .red : .primary)
								.frame(width: 34, height: 34).background(active ? Color.accentColor : Color.clear, in: Circle())
							Circle().fill(days.contains(date) ? Color.secondary : Color.clear).frame(width: 5, height: 5)
						}.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
					}.accessibilityLabel(date.formatted(date: .complete, time: .omitted))
						.accessibilityValue(days.contains(date) ? "Episodes scheduled" : "No episodes")
						.accessibilityAddTraits(active ? .isSelected : [])
				}
			}.dynamicTypeSize(...DynamicTypeSize.xLarge)
		}.buttonStyle(.plain).listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
	}
}
