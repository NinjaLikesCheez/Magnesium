import CommonUI
import RadarrAPI
import SwiftUI
import UniformTypeIdentifiers

struct BackupRecovery: View {
	private let session: RadarrSession
	private let model: Model
	@State private var acknowledgement: UUID?
	@State private var importing = false
	@State private var exporting = false
	@State private var selection: URL?
	let name: String

	init(session: RadarrSession, name: String) {
		self.session = session
		model = session.backupRecovery
		self.name = name
	}

	var body: some View {
		@Bindable var model = model
		List {
			if !model.current {
				Text("Connection changed. Reopen Backups to use the new connection.")
			} else {
				if model.busy { ProgressView("Working…") }
				if let message = model.message { Text(message) }
				if let id = model.acknowledgementID { recovery(id) }
				if model.recovering {
					Text("If the address or API key changed, edit this connection in Settings and test it again.")
				} else {
					controls
					inventory
					schedule
				}
				#if !os(iOS)
					if let problem = model.problem { errorCard(problem) }
				#endif
			}
		}
		.navigationTitle("Backups")
		.privacySensitive()
		.task { await model.refresh() }
		.refreshable { await model.refresh() }
		.sheet(item: $model.review) { review in confirmation(review) }
		.onChange(of: session.generation) { clear() }
		.onDisappear { if model.review == nil && !exporting && !importing { clear() } }
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
		#if !os(tvOS)
			.fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { result in
				switch result {
				case .success(let url): selection = url
				case .failure: model.problem = .archive
				}
			}
			.task(id: selection) {
				guard let selection else { return }
				await model.select(selection)
				if self.selection == selection { self.selection = nil }
			}
			.onChange(of: model.export != nil) { exporting = model.export != nil }
			.fileExporter(isPresented: $exporting, document: model.export.map(Document.init(archive:)),
				contentTypes: [.zip], defaultFilename: "Radarr Backup.zip"
			) { result in
				model.clearFiles()
				if case .failure = result { model.problem = .transfer }
			} onCancellation: {
				model.clearFiles()
			}
		#endif
	}

	private func clear() {
		acknowledgement = nil
		model.clearFiles()
		selection = nil
		importing = false
		exporting = false
	}

	private func recovery(_ id: UUID) -> some View {
		Section("Recovery") {
			if model.recovering {
				Button("Check Connection") { Task { await model.reconnect() } }
			}
			Text(model.recovering
				? "Verify in Radarr that it restarted and the restore is resolved before enabling changes."
				: "Verify in Radarr that the backup is no longer queued or running before enabling changes.")
			Button("Acknowledge Recovery…") { acknowledgement = id }
				.confirmationDialog("Enable administration changes?", isPresented: Binding(
					get: { acknowledgement == id }, set: { if !$0 { acknowledgement = nil } }
				)) {
					Button("I Verified Recovery in Radarr", role: .destructive) {
						Task { await model.reconnect(acknowledging: id) }
					}
					Button("Cancel", role: .cancel) {}
				} message: {
					Text("This stops tracking the request. It does not cancel it or confirm success.")
				}
		}.disabled(model.busy)
	}

	private func errorCard(_ problem: Problem) -> some View {
		ErrorPanelCard(error: problem) { model.problem = nil }
	}

	private var controls: some View {
		Section {
			Text(name).font(.headline)
			Button("Create Backup") { Task { await model.create() } }.disabled(!model.available)
			if let job = model.job {
				if job.pending {
					Text(job.status == .queued ? "Backup queued" : "Backup in progress")
					Button("Check Progress") { Task { await model.checkCreation() } }.disabled(model.busy)
				} else {
					Text(job.successful ? "Backup completed" : "Backup did not complete")
				}
			}
			#if !os(tvOS)
				Button("Choose ZIP to Restore…") { importing = true }.disabled(!model.available)
			#endif
			Button("Refresh Backups") { Task { await model.refresh() } }.disabled(model.busy)
		} footer: {
			Text("Archives may contain credentials. Only restore trusted Radarr backups. Transfers are limited to 128 MiB.")
		}
	}

	private func timestamp(_ raw: String) -> String {
		let date = (try? Date(raw, strategy: .iso8601))
			?? (try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
		return date?.formatted() ?? raw
	}

	private var inventory: some View {
		Section("On This Server") {
			if model.stale && !model.busy {
				Text("Inventory unavailable or out of date. Refresh before making changes.")
			} else if !model.stale && model.rows.isEmpty {
				Text("No backups yet.")
			}
			ForEach(model.rows) { row in
				VStack(alignment: .leading, spacing: 6) {
					Text(row.name ?? "Unnamed backup").font(.headline)
					Text("\(row.type.capitalized) · \(ByteCountFormatter.string(fromByteCount: row.size, countStyle: .file))")
					Text(timestamp(row.time)).foregroundStyle(.secondary)
					if row.actionable {
						Menu("Backup Actions") {
							#if !os(tvOS)
								Button("Download Privately…") { model.prepare(.download(row)) }
									.disabled(row.size > BackupArchive.limit)
							#endif
							Button("Restore on Server…", role: .destructive) { model.prepare(.restore(row)) }
							Button("Delete Backup…", role: .destructive) { model.prepare(.remove(row)) }
						}.disabled(!model.available || model.stale)
					} else { Text("Unsupported backup") }
				}.accessibilityElement(children: .contain)
			}
		}
	}

	private var schedule: some View {
		@Bindable var model = model
		return Section("Schedule") {
			if let current = model.schedule {
				Picker("Interval (days)", selection: $model.draft.interval) {
					ForEach(1...7, id: \.self) { Text($0.formatted()) }
				}
				Picker("Retention (days)", selection: $model.draft.retention) {
					ForEach(1...90, id: \.self) { Text($0.formatted()) }
				}
				Button("Review Changes") { model.prepare(.schedule(model.draft)) }
					.disabled(current == model.draft || !model.draft.valid)
			} else if !model.busy { Text("Schedule unavailable") }
		}.disabled(!model.available)
	}

	private func confirmation(_ review: Review) -> some View {
		NavigationStack {
			Form {
				LabeledContent("Server", value: name)
				switch review.action {
				case .schedule(let value):
					LabeledContent("Interval (days)", value: value.interval.formatted())
					LabeledContent("Retention (days)", value: value.retention.formatted())
					Text("Shorter retention can remove older automatic backups.")
				case .upload(let filename, let archive):
					LabeledContent("Local ZIP", value: filename)
					LabeledContent("Bytes", value: archive.data.count.formatted())
					Text("Uploading starts restoration immediately. There is no separate upload step.")
					replacementWarning
				case .restore(let row):
					LabeledContent("Server backup", value: row.name ?? "")
					replacementWarning
				case .remove(let row):
					LabeledContent("Server backup", value: row.name ?? "")
					Text("Permanently delete this backup from the server? This cannot be undone.")
				case .download(let row):
					LabeledContent("Server backup", value: row.name ?? "")
					Text("Save only to a private location. The ZIP can expose credentials and library data.")
				}
				if session.address.lowercased().hasPrefix("http://") {
					Text("This server uses HTTP. Data sent over this connection is not encrypted.")
				}
				Button(review.action.title, role: review.action.role) { Task { await model.confirm(review.id) } }
					.disabled(!model.available)
				Button("Cancel", role: .cancel) { model.clearFiles() }
			}
			.navigationTitle("Review Backup")
			.privacySensitive()
		}
	}

	private var replacementWarning: some View {
		Text("Restoring can replace the database, settings and API key. Newer changes may be lost. "
			+ "Restart Radarr afterwards and repair the connection if needed.")
	}

	#if !os(tvOS)
		private struct Document: FileDocument {
			static var readableContentTypes: [UTType] { [.zip] }
			let archive: BackupArchive
			init(archive: BackupArchive) { self.archive = archive }
			init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
			func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
				FileWrapper(regularFileWithContents: archive.data)
			}
		}
	#endif
}

extension BackupRecovery.Action {
	var title: String {
		switch self {
		case .download: "Download and Choose Location"
		case .upload: "Upload and Restore Now"
		case .restore: "Restore Now"
		case .remove: "Delete Backup"
		case .schedule: "Save Schedule"
		}
	}

	var role: ButtonRole? {
		switch self {
		case .remove, .restore, .upload: .destructive
		case .schedule, .download: nil
		}
	}
}
