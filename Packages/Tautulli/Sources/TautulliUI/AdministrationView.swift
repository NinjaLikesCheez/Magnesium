import CommonUI
import SwiftUI
import TautulliAPI

struct AdministrationView: View {
	@Environment(\.scenePhase) private var phase
	@State private var model: Model

	init(client: TautulliClient, operations: ServerOperations, current: @escaping @MainActor () -> Bool) {
		_model = State(initialValue: Model(client: client, operations: operations, current: current))
	}

	var body: some View {
		@Bindable var model = model
		List {
			Section {
				Toggle("Admin Mode", isOn: Binding(get: { model.enabled }, set: { model.setEnabled($0) }))
					.disabled(phase != .active || (!model.enabled && model.busy))
			} footer: {
				Text("Only enable this for a server you administer. Leaving this screen turns admin mode off.")
			}
			if model.enabled {
				if model.busy {
					ProgressView("Contacting Tautulli")
				} else if let approval = model.review {
					Section("Review Request") {
						Text(approval.action.summary)
						Button(approval.action.title, role: .destructive) {
							Task { await model.confirm(approval) }
						}
						Button("Cancel", role: .cancel) { model.review = nil }
					}
				} else {
					if let result = model.result { Text(result.rawValue) }
					Button("Reload Settings") { Task { await model.load() } }
					Section("Server Backups") {
						request(.configuration)
						request(.database)
					}
					ForEach(MonitoringDirectory.allCases, id: \.self) { directory in
						monitoring(directory)
					}
				}
			}
		}
		.navigationTitle("Administration")
		.privacySensitive()
		.task(id: model.enabled) { if model.enabled { await model.load() } }
		.onDisappear { model.setEnabled(false) }
		.onChange(of: phase) { _, value in if value != .active { model.setEnabled(false) } }
		.panel(item: $model.problem) { error in
			ErrorPanelCard(error: error, primaryButtonTitle: "Dismiss") { model.problem = nil }
		}
	}

	@ViewBuilder private func request(_ action: AdministrationAction) -> some View {
		Button {
			model.preview(action)
		} label: {
			VStack(alignment: .leading) {
				Text(action.title)
				if model.reserved.contains(action) {
					Text("Already requested. Check the server for completion.").font(.footnote)
				} else if !model.canReview(action) {
					Text("Unavailable on this server").font(.footnote)
				}
			}
		}
		.disabled(!model.canReview(action))
		if let attempt = model.acknowledgement(for: action) {
			Button("I Checked the Server · Clear Request") { model.acknowledge(action, attempt: attempt) }
				.accessibilityHint("Clears the reminder for \(action.title). Does not start another backup.")
		}
	}

	private func monitoring(_ directory: MonitoringDirectory) -> some View {
		Section {
			request(.refresh(directory))
			if model.unavailable.contains(directory) {
				Text("List unavailable. Check server support and permissions.")
			} else if let rows = model.rows[directory] {
				if rows.isEmpty { Text("No eligible entries") }
				ForEach(rows) { row in
					Button {
						model.preview(.history(row))
					} label: {
						VStack(alignment: .leading) {
							Text("\(row.name) · #\(String(row.id))")
							Text(row.history ? "Keep history: On" : "Keep history: Off")
								.font(.subheadline).foregroundStyle(.secondary)
						}
					}
					.accessibilityHint("Review a change to history tracking")
					.disabled(!model.canReview(.history(row)))
				}
			}
		} header: {
			Text(directory == .viewers ? "Viewer Monitoring" : "Library Monitoring")
		} footer: {
			Text("Only active, unarchived entries with known settings are editable. Refreshing does not scan Plex.")
		}
	}
}

private extension AdministrationAction {
	var title: String {
		switch self {
		case .configuration: "Back Up Configuration"
		case .database: "Back Up Database"
		case .refresh(.viewers): "Refresh Tautulli Viewer List"
		case .refresh(.libraries): "Refresh Tautulli Library List"
		case .history(let row): row.history ? "Stop Keeping History" : "Start Keeping History"
		}
	}

	var summary: String {
		switch self {
		case .configuration, .database:
			let contents =
				self == .configuration
				? "Configuration includes settings and may contain credentials."
				: "The database includes private viewing history and can be large."
			return """
				\(contents) Tautulli writes to its configured backup folder on the server, using additional disk space. \
				Check free space first. Nothing downloads to this device. Verify completion on the server.
				"""
		case .refresh:
			return "\(title) from Plex. This updates Tautulli’s records without starting a Plex media scan."
		case .history(let row):
			let kind = row.directory == .viewers ? "Viewer" : "Library"
			let change = row.history ? "On → Off" : "Off → On"
			return """
				\(kind): \(row.name) (#\(row.id))
				Keep history: \(change)
				Only future history tracking changes. Existing history and other settings are untouched.
				"""
		}
	}
}
