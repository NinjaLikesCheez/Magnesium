import CommonUI
import SwiftUI
import TautulliAPI

struct ReportsView: View {
	let client: TautulliClient
	let current: @MainActor () -> Bool
	@State private var model: Model

	init(client: TautulliClient, operations: ServerOperations, current: @escaping @MainActor () -> Bool) {
		_model = State(initialValue: Model(operations: operations))
		self.client = client
		self.current = current
	}

	var body: some View {
		Form {
			Picker("Report", selection: $model.metadata) {
				Text("Local usage").tag(false)
				Text("Server metadata").tag(true)
			}
			.disabled(model.action != nil)
			.onChange(of: model.metadata) { _, metadata in
				if metadata && model.libraries.isEmpty { model.action = .libraries }
			}
			Group {
				if model.metadata { metadataSections } else { usageSection }
			}
			.disabled(model.action != nil || !current())
			if let action = model.action {
				ProgressView(action.rawValue)
				if action != .create {
					Button("Cancel", role: .cancel) { model.action = nil }
				}
			}
		}
		.navigationTitle("Reports")
		.privacySensitive()
		.task(id: model.action) { [action = model.action] in
			if let action { await model.run(action, client: client, current: current) }
		}
		.sheet(item: $model.file) { file in
			if current() {
				ReportsShare(file: file) {
					if model.file === file { model.file = nil }
				}
				.onDisappear { file.remove() }
			}
		}
		.panel(item: $model.problem) { error in
			ErrorPanelCard(error: error) { model.problem = nil }
		}
		.onDisappear { model.action = nil }
	}

	private var usageSection: some View {
		Section("Local usage · CSV") {
			Stepper("Minimum completion: \(model.minimum)%", value: $model.minimum, in: 0...100, step: 5)
			Text("From the latest 25 recorded plays with known progress, including archived history.")
			LabeledContent("Fields", value: "Title, percent complete")
			Text("Reveals viewing habits. No viewer names. Created on this device for the share sheet only.")
			Button("Prepare CSV to Share", systemImage: "square.and.arrow.up") { model.action = .usage }
		}
	}

	@ViewBuilder private var metadataSections: some View {
		Section("Library metadata · JSON") {
			if model.libraries.isEmpty {
				if model.action == nil {
					Text("No movie, TV or music libraries available.")
					Button("Reload Libraries") { model.action = .libraries }
				}
			} else {
				Picker("Library", selection: Binding(get: { model.libraryID }, set: { model.choose($0) })) {
					Text("Select a library").tag("")
					ForEach(model.libraries) { library in
						Text("\(library.title) (#\(library.id))").tag(library.id)
					}
				}
				if model.library != nil && model.available.isEmpty && model.action == nil {
					Button("Reload Available Fields") { model.action = .fields }
				}
				ForEach(model.available.sorted(), id: \.self) { field in
					Toggle(
						field,
						isOn: Binding(
							get: { model.selected.contains(field) },
							set: { enabled in
								if enabled { model.selected.insert(field) } else { model.selected.remove(field) }
							}))
				}
			}
		}
		.disabled(model.job != nil || model.uncertain)
		Section("Preview") {
			LabeledContent("Fields", value: model.selected.sorted().joined(separator: ", "))
			Text("All items in this library. Reveals library contents. Tautulli keeps the export on the server.")
			Text("Optional download to the share sheet, up to 5 MiB. Temporary copies are removed after sharing.")
			if let job = model.job {
				Text("Server export #\(job.id)")
				progress
			} else if let attempt = model.reservation {
				Text("Check Tautulli for an existing export before creating another.")
				Button("I Checked Tautulli") { model.reset(attempt) }
					.disabled(model.submitting)
			} else {
				Button("Create JSON on Server") { model.action = .create }
					.disabled(model.selection == nil)
			}
		}
	}

	@ViewBuilder private var progress: some View {
		switch model.status {
		case .ready(let size):
			LabeledContent("Ready", value: Int64(size).formatted(.byteCount(style: .file)))
			Button("Download and Share JSON", systemImage: "square.and.arrow.up") { model.action = .download }
		case .failed:
			Text("Export failed")
		case .pending(let count, let total):
			if total > 0 {
				ProgressView("\(count) of \(total) items", value: Double(min(count, total)), total: Double(total))
			} else {
				Text("Processing on server")
			}
			Button("Refresh Progress") { model.action = .check }
		case nil:
			Button("Check Export Status") { model.action = .check }
		}
		if let attempt = model.reservation {
			Button("Stop Tracking · Keep Server Export") { model.reset(attempt) }
				.disabled(model.submitting)
		}
	}
}
