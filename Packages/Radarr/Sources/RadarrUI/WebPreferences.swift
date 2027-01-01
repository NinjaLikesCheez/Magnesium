import RadarrAPI
import SwiftUI

extension MediaPolicyEditor {
	@ViewBuilder var web: some View {
		Section {
			language("Web interface", .uiLanguage)
			language("Movie information", .movieInfoLanguage)
		} header: { Text("Language") } footer: {
			Text("Original uses each movie’s original language. Other values are kept until you replace them. "
				+ "Web users may need to refresh their browsers.")
		}
		Section("Calendar") {
			choice("First day of week", .firstDayOfWeek, labels: ["0": "Sunday", "1": "Monday"])
			choice("Week header", .calendarWeekColumnHeader)
		}
		Section("Dates and times") {
			choice("Short date", .shortDateFormat)
			choice("Long date", .longDateFormat)
			choice("Time", .timeFormat, labels: ["h(:mm)a": "5:30pm", "HH:mm": "17:30"])
			toggle("Show relative dates", .showRelativeDates)
		}
		Section("Appearance") {
			choice("Runtime", .movieRuntimeFormat,
				labels: ["hoursMinutes": "1h 15m", "minutes": "75 min"])
			choice("Theme", .theme, labels: ["auto": "Automatic", "light": "Light", "dark": "Dark"])
			toggle("Color impaired mode", .enableColorImpairedMode)
		}
	}

	private func language(_ title: String, _ field: MediaPolicy.Field) -> some View {
		let options = model.languages(for: field)
		let names = Dictionary(uniqueKeysWithValues: options.map { (String($0.id), $0.name) })
		return choice(title, field, options.map { String($0.id) }, labels: names).disabled(options.isEmpty)
	}
}
