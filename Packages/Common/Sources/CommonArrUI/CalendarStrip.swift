import SwiftUI

/// Format civil days in the same calendar and time zone used to group them.
public struct CalendarDayLabels {
	private let style: Date.FormatStyle

	public init(calendar: Calendar, locale: Locale) {
		style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
	}

	public func month(_ date: Date) -> String { style.month(.wide).year().format(date) }
	public func day(_ date: Date) -> String { style.day().format(date) }
	public func accessibility(_ date: Date) -> String { style.weekday(.wide).month(.wide).day().year().format(date) }
	public func section(_ date: Date) -> String { style.weekday(.wide).month(.abbreviated).day().format(date) }
	public func abbreviated(_ date: Date) -> String { style.month(.abbreviated).day().year().format(date) }
}

public struct CalendarStrip: View {
	let mode: CalendarMode
	@Binding var selected: Date
	let range: Range<Date>
	let days: Set<Date>
	let move: (Date) -> Void
	let dayStatus: (Bool) -> String

	public init(
		mode: CalendarMode, selected: Binding<Date>, range: Range<Date>, days: Set<Date>,
		dayStatus: @escaping (Bool) -> String, move: @escaping (Date) -> Void
	) {
		self.mode = mode
		_selected = selected
		self.range = range
		self.days = days
		self.dayStatus = dayStatus
		self.move = move
	}

	@Environment(\.calendar) private var calendar
	@Environment(\.locale) private var locale
	private var dates: [Date] {
		let start = range.lowerBound
		// A midnight transition can put the first day at 01:00 without shifting subsequent dots.
		var result: [Date] = []
		var day = start
		while day < range.upperBound {
			result.append(day)
			guard let next = calendar.dateInterval(of: .day, for: day)?.end, next > day else { break }
			day = next
		}
		return result
	}
	private var offset: Int { (calendar.component(.weekday, from: range.lowerBound) - calendar.firstWeekday + 7) % 7 }
	private func step(_ delta: Int) {
		if let date = calendar.date(byAdding: mode == .week ? .weekOfYear : .month, value: delta, to: selected) {
			move(date)
		}
	}
	public var body: some View {
		let labels = CalendarDayLabels(calendar: calendar, locale: locale)
		VStack(spacing: 6) {
			HStack {
				Button("Previous", systemImage: "chevron.left") { step(-1) }.frame(minWidth: 44, minHeight: 44)
				Spacer()
				Text(labels.month(selected)).font(.headline)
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
							Text(labels.day(date)).font(.body.weight(active ? .bold : .regular))
								.foregroundStyle(active ? Color.white : calendar.isDateInToday(date) ? .red : .primary)
								.frame(width: 34, height: 34).background(active ? Color.accentColor : Color.clear, in: Circle())
							Circle().fill(days.contains(date) ? Color.secondary : Color.clear).frame(width: 5, height: 5)
						}.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
					}.accessibilityLabel(labels.accessibility(date))
						.accessibilityValue(dayStatus(days.contains(date)))
						.accessibilityAddTraits(active ? .isSelected : [])
				}
			}.dynamicTypeSize(...DynamicTypeSize.xLarge)
		}.buttonStyle(.plain).listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
	}
}
