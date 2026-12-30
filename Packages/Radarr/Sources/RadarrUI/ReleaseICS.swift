import Foundation

/// A one-time snapshot, never the authenticated feed. No server, movie or installation identifiers.
enum ReleaseICS {
	static func snapshot(_ events: [ReleaseEvent], timeZone: TimeZone, now: Date, includeTitles: Bool = false) -> Data {
		let date = Date.ISO8601FormatStyle(dateSeparator: .omitted, timeZone: timeZone).year().month().day()
		let stamp = Date.ISO8601FormatStyle(dateSeparator: .omitted, timeSeparator: .omitted).format(now)
		var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Magnesium//Releases//EN"]
		for event in events {
			var summary = "\(event.kind.label) release"
			if includeTitles, let title = titleText(event.movie.title) { summary += " — \(title)" }
			// VALUE=DATE without DTEND is one all-day event, even on a clock-change day.
			lines += [
				"BEGIN:VEVENT", "UID:\(UUID().uuidString)", "DTSTAMP:\(stamp)", "CLASS:PRIVATE", "TRANSP:TRANSPARENT",
				"DTSTART;VALUE=DATE:\(date.format(event.day))", fold("SUMMARY:\(summary)"), "END:VEVENT",
			]
		}
		lines.append("END:VCALENDAR")
		return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
	}

	private static func titleText(_ title: String?) -> String? {
		guard let title, !title.isEmpty,
			title.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
			!["/", "\\", "=", "@", "apikey", "api-key"].contains(where: { title.lowercased().contains($0) })
		else { return nil }
		return title.replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: ";", with: "\\;")
	}

	private static func fold(_ line: String) -> String {
		var result = ""
		var bytes = 0
		for scalar in line.unicodeScalars {
			if bytes + scalar.utf8.count > 75 {
				result += "\r\n "
				bytes = 1
			}
			result.unicodeScalars.append(scalar)
			bytes += scalar.utf8.count
		}
		return result
	}
}
