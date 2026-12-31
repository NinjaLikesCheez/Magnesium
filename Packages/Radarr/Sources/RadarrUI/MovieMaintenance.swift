import CommonUI
import RadarrAPI
import SwiftUI

struct MovieMaintenance: View {
	@State private var model: Model
	@Environment(\.scenePhase) private var phase
	let name: String
	let title: String

	init(session: RadarrSession, id: Int, name: String, title: String) {
		_model = State(initialValue: Model(session: session, id: id))
		self.name = name
		self.title = title
	}

	var body: some View {
		List {
			Section {
				Text(title).font(.headline)
				Text(name).foregroundStyle(.secondary)
			}
			if let job = model.job {
				result(job)
			} else {
				Section {
					action(.refreshMovie(model.id), message: "Update movie information. Radarr may also rescan the folder.")
					action(.rescanMovie(model.id), message: "Check the movie folder and update Radarr’s file records.")
				} footer: {
					Text("Refresh updates metadata. Rescan checks files on disk. Neither requests a rename.")
				}
				preview
			}
		}
		.privacySensitive()
		.navigationTitle("Movie Maintenance")
		.task(id: phase == .active ? model.job?.state : nil) {
			guard phase == .active else { return }
			if model.job == nil { await model.load() } else { await model.check() }
		}
	}

	@ViewBuilder private var preview: some View {
		if let preview = model.preview {
			Section("File rename") {
				if let current = preview.current { path("Current", current) }
				if let proposed = preview.proposed { path("Proposed", proposed) }
				if !model.fresh {
					Text("This preview is out of date.")
				} else if let review = preview.review {
					action(.renameFile(review), message: "Rename \(review.current) to \(review.proposed) on disk. "
						+ "Radarr applies its naming rules when the job runs. It may also move associated extra files "
						+ "and remove empty subfolders. The movie folder won’t be renamed.")
				} else if preview.unchanged {
					Text("Radarr proposed no file changes.")
				} else {
					Text("Check for a name conflict. Only one verified file directly in the folder can be renamed.")
				}
				Button("Reload Preview") { Task { await model.load() } }
			}
			Section {
				path("Current folder", preview.folder)
				path("Radarr’s folder name example", preview.folderExample)
			} footer: {
				Text("Example only. This action doesn’t move folders.")
			}
		} else if let problem = model.problem {
			Section("Rename preview unavailable") {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Retry Preview") { Task { await model.load() } }
			}
		} else if model.loading {
			ProgressView("Checking names…")
		} else {
			Button("Load Rename Preview") { Task { await model.load() } }
		}
	}

	private func path(_ label: String, _ value: String) -> some View {
		VStack(alignment: .leading) {
			Text(label).font(.caption).foregroundStyle(.secondary)
			Text(verbatim: value).fixedSize(horizontal: false, vertical: true)
		}.accessibilityElement(children: .combine)
	}

	private func action(_ request: CommandRequest, message: String) -> some View {
		ConfirmAction(request: request, model: model, name: name, title: title, message: message)
			.disabled(!model.available)
	}

	private struct ConfirmAction: View {
		let request: CommandRequest
		let model: Model
		let name, title, message: String
		@State private var confirming = false

		var body: some View {
			Button(request.scopeTitle) { confirming = true }
				.confirmationDialog("\(request.scopeTitle) on \(name)?", isPresented: $confirming, titleVisibility: .visible) {
					Button(request.scopeTitle) { Task { await model.submit(request) } }
				} message: { Text("\(title)\n\(message)") }
		}
	}

	private func result(_ job: CommandJob) -> some View {
		Section(job.request.scopeTitle) {
			Text(job.maintenanceStatus)
			if case .renameFile(let review) = job.request {
				path("Original", review.current)
				path("Proposed", review.proposed)
				if let location = model.location {
					switch location {
					case .original: Text("File still listed at its original path on disk.")
					case .proposed: Text("File found at the proposed path on disk.")
					case .unknown: Text("File location unverified. Check Radarr before trying again.")
					}
				}
				if job.canDismiss { Button("Check File Again") { Task { await model.check() } } }
			}
			if job.canDismiss { Button("Dismiss Result") { model.dismiss(job) } }
		}
	}
}

extension CommandJob {
	fileprivate var maintenanceStatus: String {
		switch state {
		case .rejected: "Not accepted. Check the movie and reload the preview before trying again."
		case .submissionUncertain, .vanished, .cancellationUncertain:
			"Outcome unknown. Check Radarr before repeating this action."
		case .completed: "Command completed."
		case .failed: "Command failed."
		default: statusText
		}
	}
}
