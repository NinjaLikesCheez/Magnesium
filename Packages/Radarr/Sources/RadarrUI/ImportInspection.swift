import CommonUI
import RadarrAPI
import SwiftUI

struct ImportFolders: View {
	let session: RadarrSession
	let name: String
	@State private var folders: RootFolders.Model

	init(session: RadarrSession, name: String) {
		self.session = session
		self.name = name
		_folders = State(initialValue: RootFolders.Model(session: session))
	}

	var body: some View {
		List {
			FolderBrowser(model: folders, adding: false) { path in
				NavigationLink("Inspect \(path)") {
					ImportInspection(session: session, source: .folder(path), name: name)
				}.disabled(DownloadScan(.folder(path)) == nil)
			}
			#if !os(iOS)
				if let problem = folders.problem { errorCard(problem) }
			#endif
		}
		.privacySensitive()
		.navigationTitle("Inspect a Folder")
		#if os(iOS)
			.panel(item: $folders.problem) { errorCard($0) }
		#endif
	}

	private func errorCard(_ problem: RootFolders.Model.Problem) -> some View {
		ErrorPanelCard(error: problem) { folders.problem = nil }
	}
}

extension ImportInspection.Model.Confirmation {
	var message: String {
		"""
		Radarr may copy, move or replace files from \(target.path). Preview filters do not limit this scan.

		After a successful import, Radarr may recursively delete the source directory \
		and all remaining files, including non-video files.
		"""
	}
}

struct ImportInspection: View {
	@State private var model: Model
	@State private var approval: Model.Confirmation?
	@State private var manual: ManualReview?
	@State private var retry = UUID()
	let name: String

	init(session: RadarrSession, source: ImportSource, name: String) {
		self.name = name
		_model = State(initialValue: Model(session: session, source: source))
	}

	var body: some View {
		List {
			Section {
				switch model.source {
				case .folder(let path): Text(verbatim: path)
				case .download(let item):
					Text(verbatim: item.heading)
					if DownloadScan(model.source) == nil {
						Text("File review requires a completed download with an output path. Check Queue for updates.")
					} else {
						Text("Review individual files. Scanning the download folder could import or delete unrelated files.")
					}
				}
				Toggle("Hide Existing Files", isOn: $model.filterExistingFiles)
				if model.loading {
					ProgressView("Inspecting files…")
				} else {
					Button(model.stale ? "Preview may be outdated. Retry" : "Refresh Preview", systemImage: "arrow.clockwise") {
						retry = UUID()
					}
				}
			} header: {
				Text(verbatim: name).textCase(nil)
			} footer: {
				Text("Previewing files does not import them. The filter only affects this preview.")
			}
			#if !os(iOS)
				if let problem = model.problem { errorCard(problem) }
			#endif
			if let items = model.items {
				Section("Candidates (\(items.count))") {
					if items.isEmpty {
						Text("No candidates returned. Files may be hidden, unavailable or still downloading.")
					}
					ForEach(items) { candidate in CandidateRow(item: candidate) }
				}
			}
			if let job = model.job {
				ScanStatus(job: job, commands: model.commands)
			} else if model.reviewSnapshot != nil, model.items?.isEmpty == false {
				Button("Match and Review Files…") { manual = ManualReview(model) }
			}
			if let scan = model.scan {
				Section {
					Button("Scan and Import…", role: .destructive) { approval = scan }
				} footer: {
					Text("Radarr will scan the entire location, including files outside this preview.")
				}
			}
		}
		.privacySensitive()
		.navigationTitle("Import Preview")
		.sheet(item: $manual) { ManualReviewSheet(model: $0, name: name) }
		.task(id: Load(filter: model.filterExistingFiles, retry: retry)) { await model.load() }
		.refreshable { await model.load() }
		.confirmationDialog(
			"Scan and import on \(name)?",
			isPresented: Binding(get: { approval != nil }, set: { if !$0 { approval = nil } }),
			titleVisibility: .visible, presenting: approval
		) { snapshot in
			Button("Scan and Import", role: .destructive) { Task { await model.confirm(snapshot) } }
		} message: { snapshot in
			Text(verbatim: snapshot.message)
		}
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
	}

	private struct Load: Equatable {
		let filter: Bool
		let retry: UUID
	}

	private func errorCard(_ problem: ConnectionForm.Model.Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: "Refresh Preview") { retry = UUID() }
	}
}

struct CandidateRow: View {
	let item: ImportCandidate

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			Text(verbatim: [item.relativePath, item.name].compactMap { $0 }.first { !$0.isEmpty } ?? item.path)
				.font(.headline)
			Text("Movie: \(item.movie?.title ?? "No match")\(item.movie?.year.map { " (\($0))" } ?? "")")
			Text("Quality: \(item.quality?.quality?.name ?? "Unknown")")
			let languages = item.languages?.compactMap(\.name).joined(separator: ", ") ?? ""
			Text("Languages: \(languages.isEmpty ? "Unknown" : languages)")
			if let file = item.movieFileId, file > 0 { Label("Existing file", systemImage: "doc") }
			if let rejections = item.rejections {
				ForEach(rejections.indices, id: \.self) { index in
					Label(rejections[index].reason ?? "Rejected by Radarr", systemImage: "exclamationmark.triangle")
				}
			}
		}
		.font(.subheadline)
		.accessibilityElement(children: .combine)
	}
}
