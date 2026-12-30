import Foundation

public enum CalendarMode: String, Codable, CaseIterable, Sendable {
	case agenda = "Up Next"
	case week = "Week"
	case month = "Month"

	public func window(for date: Date, calendar: Calendar) -> Range<Date> {
		let start = calendar.startOfDay(for: date)
		if self != .agenda, let period = calendar.dateInterval(of: self == .week ? .weekOfYear : .month, for: start) {
			return period.start..<period.end
		}
		let end = calendar.date(byAdding: .day, value: 14, to: start) ?? start
		return start..<calendar.startOfDay(for: end)
	}
}
