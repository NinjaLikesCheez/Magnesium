import SwiftUI
import TautulliAPI

struct HistoryFilters: View {
	@Environment(\.dismiss) private var dismiss
	let client: TautulliClient
	@Binding var query: HistoryQuery
	@State private var draft: HistoryQuery
	@State private var viewers: [HistoryOption] = []
	@State private var libraries: [HistoryOption] = []
	@State private var date: Date

	private static var calendarDay: DateFormatter {
		let formatter = DateFormatter()
		formatter.locale = Locale(identifier: "en_US_POSIX")
		formatter.calendar = Calendar(identifier: .gregorian)
		formatter.dateFormat = "yyyy-MM-dd"
		return formatter
	}

	init(client: TautulliClient, query: Binding<HistoryQuery>) {
		self.client = client
		_query = query
		_draft = State(initialValue: query.wrappedValue)
		_date = State(initialValue: Self.calendarDay.date(from: query.wrappedValue.day) ?? Date())
	}

	var body: some View {
		NavigationStack {
			Form {
				Section {
					Picker("Sort by", selection: $draft.sort) {
						Text("Date").tag("date")
						Text("Title").tag("full_title")
						Text("Duration").tag("duration")
						Text("Viewer").tag("friendly_name")
					}
					Toggle("Ascending", isOn: $draft.ascending)
					Toggle("Group resumed plays", isOn: $draft.grouped)
					Toggle("Include archived", isOn: $draft.archived)
				}
				Section {
					options("Viewer", selection: $draft.user, values: viewers)
					options("Library", selection: $draft.library, values: libraries)
					Picker("Media", selection: $draft.media) {
						Text("All").tag("")
						Text("Movies").tag("movie")
						Text("Episodes").tag("episode")
						Text("Music").tag("track")
						Text("Live TV").tag("live")
					}
					Picker("Playback", selection: $draft.decision) {
						Text("All").tag("")
						Text("Direct Play").tag("direct play")
						Text("Remux").tag("copy")
						Text("Transcode").tag("transcode")
					}
				} footer: {
					Text("Completion is shown on each play. Tautulli does not offer a server-wide completion filter.")
				}
				Section {
					Toggle(
						"Specific day",
						isOn: Binding(
							get: { !draft.day.isEmpty },
							set: { draft.day = $0 ? Self.calendarDay.string(from: date) : "" }))
					if !draft.day.isEmpty {
						DatePicker("Server date", selection: $date, displayedComponents: .date)
							.onChange(of: date) { draft.day = Self.calendarDay.string(from: date) }
					}
				} footer: {
					Text("Day boundaries use the server’s time zone, which may differ from this iPhone’s.")
				}
				Button("Reset Filters") { draft = HistoryQuery() }
			}
			.navigationTitle("History Filters")
			.toolbar {
				ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
				ToolbarItem(placement: .confirmationAction) {
					Button("Apply") {
						query = draft
						dismiss()
					}
				}
			}
			.task {
				viewers = (try? await client.historyOptions(libraries: false)) ?? []
				libraries = (try? await client.historyOptions(libraries: true)) ?? []
			}
		}
	}

	private func options(_ title: String, selection: Binding<String>, values: [HistoryOption]) -> some View {
		Picker(title, selection: selection) {
			Text(values.isEmpty ? "All · list unavailable" : "All").tag("")
			if !selection.wrappedValue.isEmpty && !values.contains(where: { $0.id == selection.wrappedValue }) {
				Text("#\(selection.wrappedValue)").tag(selection.wrappedValue)
			}
			ForEach(values) { Text($0.name).tag($0.id) }
		}
	}
}
