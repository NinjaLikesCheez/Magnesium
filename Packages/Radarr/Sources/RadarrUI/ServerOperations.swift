import CommonUI
import RadarrAPI
import SwiftUI

struct ServerOperations: View {
	let session: RadarrSession
	let name: String
	@State private var section = SectionChoice.tasks
	@State private var review: Review?
	@State private var stopTracking = false
	@State private var refreshLogs = UUID()

	private enum SectionChoice: String, CaseIterable {
		case tasks = "Scheduled Tasks"
		case lifecycle = "Updates & Power"
		case events = "Events"
		case logs = "Application Logs"
		case updates = "Update Logs"
	}

	private var model: Model { Model.shared(session) }

	var body: some View {
		@Bindable var model = self.model
		List {
			Section {
				Text(verbatim: name).font(.headline).privacySensitive()
				Picker("Inspect", selection: $section) {
					ForEach(SectionChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
				}
				Button("Refresh") {
					refreshLogs = UUID()
					Task { await model.load() }
				}.disabled(model.busy || model.checking)
				if model.busy { ProgressView("Checking with Radarr…") }
				if model.stale && model.server != nil { Text("Server data may be out of date.").foregroundStyle(.secondary) }
			}
			#if !os(iOS)
				if let problem = model.problem { errorCard(problem) }
			#endif
			activity
			switch section {
			case .tasks: schedule
			case .lifecycle: lifecycle
			case .events, .logs, .updates:
				AdminLogs(session: session, kind: logKind, refresh: refreshLogs, problem: $model.problem,
					canClear: model.canSubmit, clear: { review = model.review(.clearEvents) })
					.id(section).id(session.generation)
			}
		}
		.navigationTitle("Server Operations")
		.task(id: session.generation) {
			review = nil
			if model.pending == nil { await model.load() }
		}
		.task(id: model.pending?.id) {
			guard model.pending != nil else { return }
			await model.observe()
		}
		.onChange(of: model.outcome) { _, result in
			if result == .completed && model.lastAction == .clearEvents { refreshLogs = UUID() }
		}
		.confirmationDialog(review?.action.title ?? "Confirm", isPresented: Binding(
			get: { review != nil }, set: { if !$0 { review = nil } }), titleVisibility: .visible, presenting: review
		) { item in
			Button(item.action.title, role: .destructive) { Task { await model.submit(item) } }
			Button("Cancel", role: .cancel) {}
		} message: { item in
			Text("\(name): \(item.action.warning)")
		}
		.confirmationDialog("Stop tracking on this device?", isPresented: $stopTracking, titleVisibility: .visible) {
			Button("Stop Tracking", role: .destructive) { model.dismissTracking() }
		} message: {
			Text("This does not cancel work on \(name). Verify the result there before requesting another action.")
		}
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
	}

	private var logKind: AdminLogKind? {
		switch section {
		case .logs: .application
		case .updates: .update
		default: nil
		}
	}

	private func errorCard(_ problem: Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: "Close") { model.problem = nil }
	}

	@ViewBuilder private var activity: some View {
		if let action = model.lastAction, let outcome = model.outcome {
			Section(action.title) {
				Text(outcome.rawValue)
				if model.pending != nil {
					Button("Check Status") { Task { await model.check() } }.disabled(model.checking || model.busy)
					if outcome == .unverified || outcome == .expectedOffline {
						Button("Stop Tracking…") { stopTracking = true }
					}
				}
			}
		}
		if !model.active.isEmpty {
			Section("Active Work") {
				ForEach(model.active) { job in
					LabeledContent(job.name, value: job.status == .started ? "Running" : "Queued").privacySensitive()
				}
				Text("Refresh when these jobs finish to enable maintenance.").font(.footnote)
			}
		} else if !model.canSubmit && !model.stale && !model.busy && model.pending == nil {
			Text("Resolve pending jobs before starting maintenance.")
		}
	}

	@ViewBuilder private var schedule: some View {
		if let tasks = model.tasks {
			Section("Scheduled Tasks") {
				Text("Radarr sets the schedule. Times are shown in your time zone and depend on the server clock.")
					.font(.footnote)
				if tasks.isEmpty { Text("No scheduled tasks.") }
				ForEach(tasks) { task in
					DisclosureGroup(task.name ?? task.taskName ?? "Unknown task") {
						LabeledContent("Last run", value: Self.date(task.lastExecution))
						LabeledContent("Duration", value: task.duration ?? "Unknown")
						LabeledContent("Next run", value: task.interval == 0 ? "Disabled" : Self.date(task.nextExecution))
						if let interval = task.interval, interval > 0 {
							LabeledContent("Interval", value: "\(interval) min")
						}
						if let job = task.maintenance {
							actionButton(.maintenance(task.id, job))
						} else {
							Text("Manual runs aren’t supported for this task.").font(.footnote)
						}
					}
				}
			}
		} else if !model.busy { Text("Schedule unavailable. Refresh to try again.") }
	}

	@ViewBuilder private var lifecycle: some View {
		if let server = model.server {
			Section("Radarr \(server.version)") {
				if let available = model.available {
					LabeledContent("Available", value: available)
					if model.canInstall { actionButton(.install(available)) }
				} else if model.history?.isEmpty == false { Text("No newer version reported.") }
				if server.container {
					Text("Update this container through its host, not through Radarr.")
				} else if !server.builtIn || (model.canSubmit && model.available != nil && !model.canInstall) {
					Text("Use the host to update. Only verified built-in updates within the current major version are supported.")
				}
			}
			Section("Service") {
				actionButton(.restart)
				actionButton(.shutdown)
			}
			Section("Version History") {
				if let history = model.history {
					if history.isEmpty { Text("No release history reported.") }
					ForEach(history) { update in
						VStack(alignment: .leading) {
							Text(verbatim: update.version).font(.headline)
							if update.installed { Text("Current version") }
							if update.latest { Text("Latest release") }
							Text("Released: \(Self.date(update.releaseDate))")
							if let installed = update.installedOn { Text("Installed: \(Self.date(installed))") }
						}
					}
				} else { Text("Update history unavailable. Refresh to try again.") }
			}
		} else if !model.busy { Text("Server status unavailable. Refresh to try again.") }
	}

	private func actionButton(_ action: ServerOperationAction) -> some View {
		Button(action.title + "…") { review = model.review(action) }
			.disabled(model.review(action) == nil)
	}

	static func date(_ raw: String?) -> String {
		guard let raw, !raw.hasPrefix("0001-"),
			let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: raw.contains(".")).parse(raw)
		else { return "Unknown" }
		return date.formatted(date: .abbreviated, time: .standard)
	}
}

private extension ServerOperationAction {
	var title: String {
		switch self {
		case .maintenance(_, .health): "Run Health Check"
		case .maintenance(_, .cache): "Clear Expired Cache"
		case .maintenance(_, .housekeeping): "Run Housekeeping"
		case .install(let version): "Install Radarr \(version)"
		case .restart: "Restart Radarr"
		case .shutdown: "Shut Down Radarr"
		case .clearEvents: "Clear All Events"
		}
	}

	var warning: String {
		switch self {
		case .maintenance(_, .health): "Check server health now. This does not change the schedule."
		case .maintenance(_, .cache): "Remove expired cache entries now. Requests may be slower while caches refill."
		case .maintenance(_, .housekeeping): "Clean up obsolete database records. This can temporarily slow Radarr."
		case .install: "Install the latest update and interrupt service. Radarr may restart."
		case .restart: "Interrupt active connections and temporarily stop Radarr."
		case .shutdown: "Stop Radarr. You may need to start it again from the host."
		case .clearEvents: "Permanently remove every event, including other pages and levels. Log files stay on disk."
		}
	}
}
