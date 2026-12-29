import SonarrAPI
import SwiftUI

struct ServerPreferences: View {
	let client: Client
	let server: String
	let section: ServerConfig
	var backupOnly = false
	var updatesOnly = false
	@State var unixHost = false
	@State var examples: [String: String]?
	@State var previewFailure: String?
	@State var previewing = false
	@State private var revision = UUID()
	@State var draft: SettingsDraft?
	@State private var syncTags: [String: String] = [:]
	@State private var languages: [Named] = []
	@State private var busy = false
	@State private var review = false
	@State private var message: String?
	@State private var uncertain = false
	@State private var errors: [String: String] = [:]
	private struct PreviewKey: Equatable { let values: [String: String]?; let revision: UUID }
	var body: some View {
		Form {
			if let message { Text(message) }
			if let draft {
				switch section {
				case .host:
					if updatesOnly {
						entry("branch", "Update branch"); toggle("updateAutomatically", "Automatic updates")
						choose("updateMechanism", "Mechanism", ["builtIn", "script"]); entry("updateScriptPath", "Update script")
						Text("Branch changes can install unstable builds. Automatic updates may interrupt service.")
					} else if backupOnly {
						entry("backupFolder", "Folder"); entry("backupInterval", "Interval (days)")
						entry("backupRetention", "Retention (days)")
					} else {
						hostSettings
					}
				case .ui: web
				case .naming: naming
				case .media: media
				case .importlist:
					Section("Series no longer on any list") {
						choose("listSyncLevel", "Sync level", ["disabled", "logOnly", "keepAndUnmonitor", "keepAndTag"])
						if value("listSyncLevel") == "keepAndTag" {
							choose("listSyncTag", "Tag", syncTags.keys.sorted(), labels: syncTags)
						}
						Text("Unmonitoring stops future automatic downloads. Tagging keeps it for review.")
					}
				case .downloadclient:
					Section("Download handling") {
						entry("downloadClientWorkingFolders", "Working folders")
						toggle("enableCompletedDownloadHandling", "Import completed downloads")
						toggle("autoRedownloadFailed", "Automatically replace failed downloads")
						toggle("autoRedownloadFailedFromInteractiveSearch", "Replace failed interactive selections")
						Text("Automatic replacement may queue new downloads after a failure.")
					}
				case .indexer:
					Section("Indexer options") {
						entry("minimumAge", "Minimum age (minutes)")
						entry("retention", "Retention (days)")
						entry("maximumSize", "Maximum size (MB)")
						entry("rssSyncInterval", "RSS sync interval (minutes)")
						Text("An interval of 0 disables scheduled RSS sync.")
					}
				}
				Button("Review Changes") { review = true }
					.disabled(draft.changed.isEmpty || uncertain)
					.buttonStyle(.borderedProminent)
			}
			if busy { ProgressView() }
			if draft == nil || uncertain { Button("Reload Settings") { Task { await load() } } }
		}.disabled(busy)
			.task { await load() }
			.task(id: PreviewKey(values: draft?.values, revision: revision)) { await preview() }
			.confirmationDialog("Save changes on \(server)?", isPresented: $review, titleVisibility: .visible) {
				Button("Save") { Task { await save() } }
			} message: {
				Text(
					(section == .host ? "Restart may be needed. Network or login changes can disconnect clients. " : "")
						+ (draft?.changed.joined(separator: ", ") ?? ""))
			}
	}
	private func load() async {
		guard !busy else { return }
		busy = true
		defer { busy = false }
		do {
			draft = try await client.settings(section)
			uncertain = false
			errors = [:]
			message = nil
			if section == .media || section == .host, let status = try? await client.hostStatus() {
				let osName = status.osName?.lowercased() ?? ""
				unixHost = status.isDocker == true || (!osName.isEmpty && !osName.contains("windows"))
			}
			if section == .importlist {
				for item in (try? await client.tags()) ?? [] {
					if let id = item.id { syncTags[String(id)] = item.label }
				}
			}
			if section == .ui {
				languages = (try? await client.get("language")) ?? []
			}
		} catch { message = Problem(error).subtitle }
	}
	private func save() async {
		guard let draft, !busy, !uncertain else { return }
		busy = true
		errors = [:]
		defer { busy = false }
		do {
			self.draft = try await client.saveSettings(draft)
			revision = UUID()
			message = "Saved and verified on \(server)."
		} catch Failure.validation(let issues) {
			message = "Check your changes. Sonarr rejected the settings."
			for issue in issues {
				errors[issue.propertyName.lowercased()] =
					section == .host ? "Invalid setting" : HistoryEvent.safe(issue.errorMessage ?? "Invalid value")
			}
		} catch ConfigError.outdated {
			uncertain = true
			message = "Settings changed on Sonarr. Reload before editing again."
		} catch ConfigError.unconfirmed {
			uncertain = true
			message = "Save not verified. Reload to check the server before retrying."
		} catch { message = Problem(error).subtitle }
	}
	func value(_ key: String) -> String { draft?.values[key] ?? "" }
	func binding(_ key: String) -> Binding<String> {
		Binding(
			get: { value(key) },
			set: {
				draft?.values[key] = $0; message = nil; errors[key.lowercased()] = nil
			})
	}
	@ViewBuilder func error(_ key: String) -> some View {
		if let text = errors[key.lowercased()] { Text(text).foregroundStyle(.red) }
	}
	@ViewBuilder func toggle(_ key: String, _ title: String) -> some View {
		if draft?.values[key] != nil {
			Toggle(title, isOn: Binding(get: { value(key) == "true" }, set: { binding(key).wrappedValue = String($0) }))
			error(key)
		}
	}
	@ViewBuilder func choose(
		_ key: String, _ title: String, _ options: [String], labels: [String: String] = [:]
	) -> some View {
		if let current = draft?.values[key] {
			Picker(title, selection: binding(key)) {
				if !options.contains(current) { Text("Current: \(current)").tag(current) }
				ForEach(options, id: \.self) { Text(labels[$0] ?? $0).tag($0) }
			}
			error(key)
		}
	}
	private var web: some View {
		Group {
			Section("Sonarr web interface") {
				Text("These preferences affect the server’s web interface, not Magnesium’s locale or appearance.")
				let choices = languages.filter { ($0.id ?? 0) > 0 && !["Unknown", "Any", "Original"].contains($0.name ?? "") }
				let ids = choices.compactMap { $0.id.map(String.init) }
				let labels = Dictionary(zip(ids, choices.map { $0.name ?? "Unknown" }), uniquingKeysWith: { first, _ in first })
				choose("uiLanguage", "Language", ids, labels: labels)
				if ids.isEmpty { Text("Language list unavailable. The current language will be preserved.") }
				choose("theme", "Theme", ["auto", "light", "dark"])
				toggle("enableColorImpairedMode", "Color Impaired Mode")
			}
			Section {
				let days = Calendar.current.weekdaySymbols
				let keys = days.indices.map(String.init)
				choose("firstDayOfWeek", "First weekday", keys, labels: Dictionary(uniqueKeysWithValues: zip(keys, days)))
				format("calendarWeekColumnHeader", "Week header", ["ddd M/D", "ddd MM/DD", "ddd D/M", "ddd DD/MM"])
				format(
					"shortDateFormat", "Short date",
					["MMM D YYYY", "DD MMM YYYY", "MM/D/YYYY", "MM/DD/YYYY", "DD/MM/YYYY", "YYYY-MM-DD"])
				format("longDateFormat", "Long date", ["dddd, MMMM D YYYY", "dddd, D MMMM YYYY"])
				format("timeFormat", "Time", ["h(:mm)a", "HH:mm"])
				toggle("showRelativeDates", "Relative dates")
				if value("showRelativeDates") == "true" { Text("Today · Yesterday").foregroundStyle(.secondary) }
			} header: {
				Text("Calendar and Dates")
			} footer: {
				Text("Examples use this device’s language. Sonarr applies the selected web language.")
			}
		}
	}
	@ViewBuilder private func format(_ key: String, _ title: String, _ options: [String]) -> some View {
		choose(key, title, options)
		if options.contains(value(key)) {
			Text(Self.example(value(key), date: Date())).foregroundStyle(.secondary)
		}
	}
	static func example(_ pattern: String, date: Date) -> String {
		let formatter = DateFormatter()
		formatter.locale = Locale.current
		let clock = Calendar.current.component(.minute, from: date) == 0 ? "ha" : "h:mma"
		formatter.dateFormat =
			pattern == "h(:mm)a"
			? clock
			: pattern.replacingOccurrences(of: "dddd", with: "EEEE")
				.replacingOccurrences(of: "ddd", with: "EEE").replacingOccurrences(of: "D", with: "d").replacingOccurrences(
					of: "YYYY", with: "yyyy")
		return formatter.string(from: date)
	}
}
