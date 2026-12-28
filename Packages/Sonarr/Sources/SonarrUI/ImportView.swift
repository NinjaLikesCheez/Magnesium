import SonarrAPI
import SwiftUI

@MainActor @Observable final class Discovery {
	var rows: [ImportRow] = []
	var loading = false
	var problem: String?
	var ready = false
	var revision = UUID()
	var edited = false
	var selection = Set<String>()
	var uncertain = Set<String>()
	func reset() {
		revision = UUID()
		rows = []
		selection = []; uncertain = []; edited = false
		problem = nil
		ready = false
		loading = false
	}
	func load(_ source: ImportSource, filter: Bool, client: Client) async {
		reset()
		let token = revision
		loading = true
		defer { if revision == token { loading = false } }
		do {
			let result = try await client.preview(source, filterExisting: filter)
			guard token == revision, !Task.isCancelled else { return }
			rows = result
			ready = true
		} catch {
			if token == revision && !Task.isCancelled {
				problem = "Sonarr could not scan this location. Check the path and permissions."
			}
		}
	}
}

struct ImportLabel: View {
	let row: ImportRow
	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			Text(row.relativePath ?? row.name ?? row.path).font(.headline)
			Text(row.series?.title ?? "Unmatched series")
			if let episodes = row.episodes, !episodes.isEmpty {
				Text(episodes.map { $0.activityTitle(type: row.series?.seriesType) }.joined(separator: ", "))
			} else {
				Text("No episode matched").foregroundStyle(.orange)
			}
			Text(
				[
					row.quality?.quality?.name, row.languages?.compactMap(\.name).joined(separator: ", "),
					row.customFormatScore.map { "Score \($0)" },
				].compactMap { $0 }.joined(separator: " · ")
			).foregroundStyle(.secondary)
			if let size = row.size { Text(size, format: .byteCount(style: .file)) }
			if let path = row.series?.path { Label(path, systemImage: "folder").font(.caption) }
			if row.episodes?.contains(where: { $0.hasFile }) == true {
				Label("Existing file may be replaced", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
			}
			ForEach(Array((row.rejections ?? []).enumerated()), id: \.offset) { _, reason in
				Label(reason.reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
			}
		}.font(.subheadline).padding(.vertical, 4)
	}
}

struct ImportView: View {
	let library: Library
	var download: QueueEntry?
	@State private var model = Discovery()
	@State private var folder = ""
	@State private var browser = false
	@State private var filter = true
	@State private var seriesMode = false
	@State private var showID: Int?
	@State private var season: Int?
	@State private var request: UUID?
	@State private var confirm = false
	@State private var sending = false
	@State private var message: String?
	@State private var jobID: Int?
	private var source: ImportSource {
		if let download, let id = download.downloadId { return .download(id, download.outputPath) }
		if seriesMode { return .library(showID ?? 0, season) }
		return .folder(folder)
	}
	var body: some View {
		List {
			Section("Source") {
				if let download {
					Text(download.title ?? download.heading); if let path = download.outputPath { Text(path).font(.caption) }
				} else {
					sourcePicker
				}
				if !seriesMode { Toggle("Skip Existing Files", isOn: $filter) }
				if model.loading {
					Button("Cancel Preview") {
						request = nil; model.reset()
					}
				} else {
					Button("Preview Files", systemImage: "doc.text.magnifyingglass") {
						request = UUID(); message = nil
					}
					.buttonStyle(.borderedProminent).controlSize(.large)
					.disabled(download == nil && (seriesMode ? showID == nil : folder.isEmpty))
				}
			}.disabled(sending || jobID != nil)
			if let message { Text(message) }
			if let problem = model.problem { Text(problem) }
			if model.loading { ProgressView("Checking files") }
			if model.ready {
				if model.rows.isEmpty { ContentUnavailableView("No files found", systemImage: "folder") } else { review }
			}
		}
		.navigationTitle("Import")
		.task {
			if library.shows == nil { await library.refresh() }; finished()
		}
		.sheet(isPresented: $browser) { FolderPicker(client: library.client) { folder = $0 } }
		.onChange(of: source) { invalidate() }
		.onChange(of: filter) { invalidate() }
		.task(id: request) {
			guard let request else { return }
			await model.load(source, filter: filter, client: library.client)
			if self.request == request { self.request = nil }
		}
		.onChange(of: library.jobs.revision) { finished() }
		.confirmationDialog(
			"Process the entire source on \(library.serverName)?", isPresented: $confirm, titleVisibility: .visible
		) {
			Button("Start Automatic Import", role: .destructive) { submit() }
			Button("Cancel", role: .cancel) {}
		} message: {
			Text(
				"Sonarr will rescan \(source.path ?? "") using Auto mode. This can move or replace files, including new arrivals."
			)
		}
	}
	@ViewBuilder private var sourcePicker: some View {
		Picker("Location", selection: $seriesMode) {
			Text("Folder").tag(false); Text("Library").tag(true)
		}.pickerStyle(.segmented)
		if seriesMode {
			Picker("Series", selection: $showID) {
				Text("Choose Series").tag(Int?.none)
				ForEach(library.shows ?? []) { Text($0.title).tag(Optional($0.id)) }
			}.onChange(of: showID) { season = nil }
			Picker("Season", selection: $season) {
				Text("All").tag(Int?.none)
				ForEach(library.shows?.first { $0.id == showID }?.seasons ?? [], id: \.seasonNumber) { item in
					Text(item.seasonNumber == 0 ? "Specials" : "Season \(item.seasonNumber)").tag(Optional(item.seasonNumber))
				}
			}
			Text("Checks files already in this series folder.").font(.caption)
		} else {
			Button("Choose Server Folder", systemImage: "folder") { browser = true }
			if !folder.isEmpty { Text(folder) }
		}
	}
	@ViewBuilder private var review: some View {
		ImportActions(library: library, model: model).disabled(sending || jobID != nil)
		if let path = source.path, !path.isEmpty, model.selection.isEmpty, !model.edited {
			Section {
				Button("Automatic Import") { confirm = true }
					.disabled(
						sending || jobID != nil || model.rows.contains { !$0.matched || $0.blocked || $0.series?.path == nil })
			} footer: {
				Text("Processes the entire source using Sonarr’s rules. Resolve rejected files first.")
			}
		}
	}
	private func invalidate() { request = nil; model.reset(); message = nil }
	private func submit() {
		guard !sending, jobID == nil else { return }
		sending = true
		let target = source
		Task {
			defer { sending = false }
			do {
				let job = try await library.client.scan(target)
				jobID = job.id
				library.jobs.trackImport(job)
				message = "Automatic import submitted."
				finished()
			} catch { model.reset(); message = "Import not confirmed. Check History before trying again." }
		}
	}
	private func finished() {
		guard let id = jobID, !library.jobs.tracking(id) else { return }
		let job = library.jobs.jobs[id]
		message =
			job?.result == "unsuccessful"
			? "No files imported. Preview again to review." : "Scan ended. Check History for imported files."
		jobID = nil
		model.reset()
		library.activityRevision = UUID()
		Task { await library.refresh() }
	}
}
