import RadarrAPI
import SwiftUI

struct AdminLogs: View {
	let session: RadarrSession
	let kind: AdminLogKind?
	let refresh: UUID
	@Binding var problem: ServerOperations.Problem?
	let canClear: Bool
	let clear: () -> Void

	private struct Request: Equatable {
		let generation, refresh: UUID
		let level: AdminLogEvent.Level
		let page: Int
		let file: AdminLogFile?
	}

	@State private var level = AdminLogEvent.Level.all
	@State private var page = 1
	@State private var file: AdminLogFile?
	@State private var events: RadarrPage<AdminLogEvent>?
	@State private var files: [AdminLogFile]?
	@State private var text: String?
	@State private var summary: String?
	@State private var loading = false
	@State private var loaded: Request?
	@State private var attempt = UUID()

	private var request: Request {
		Request(generation: session.generation, refresh: refresh, level: level, page: page, file: file)
	}

	var body: some View {
		let query = request
		Section {
			if kind != nil {
				fileBrowser
			} else {
				eventBrowser
			}
			if loading { ProgressView("Reading log…") }
			if loaded == request, !loading, file != nil || kind == nil {
				Text("Only severity counts are shared. All messages, names and timestamps are omitted.")
					.font(.footnote)
				#if !os(tvOS)
					if let summary {
						ShareLink(item: summary) {
							Label(file == nil ? "Share Page Summary" : "Share Log Summary", systemImage: "square.and.arrow.up")
						}
					} else {
						Text("No recognized severity levels to share.").foregroundStyle(.secondary)
					}
				#endif
			}
		} header: {
			Text(kind?.rawValue ?? "Events")
		}.task(id: query) { await load(query) }
	}

	@ViewBuilder private var eventBrowser: some View {
		Picker("Minimum severity", selection: Binding(get: { level }, set: { level = $0; page = 1 })) {
			ForEach(AdminLogEvent.Level.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
		}
		if loaded == request, let events {
			if events.records.isEmpty { Text("No events for this page and level.") }
			ForEach(events.records) { event in
				DisclosureGroup {
					Text(verbatim: event.logger ?? "Unknown source")
					Text(verbatim: event.message ?? "No message")
					if let exception = event.exception { Text(verbatim: exception).font(.footnote.monospaced()) }
				} label: {
					VStack(alignment: .leading) {
						Text("\(event.level ?? "Unknown") · \(ServerOperations.date(event.time))").font(.caption)
						Text(verbatim: event.message ?? "No message").lineLimit(2)
					}
				}.privacySensitive()
			}
			Text("Page \(page) · \(events.totalRecords) events")
			Button("Next Page") { page += 1 }.disabled(page * events.pageSize >= events.totalRecords)
			Button("Clear All Events…", role: .destructive, action: clear).disabled(!canClear || events.totalRecords == 0)
		}
		if page > 1 { Button("Previous Page") { page -= 1 } }
	}

	@ViewBuilder private var fileBrowser: some View {
		if let file {
			Button(loading ? "Cancel and Return to Files" : "Back to Files") { self.file = nil }
			Text(verbatim: file.filename).font(.headline).privacySensitive()
			if loaded == request, let text {
				if text.isEmpty { Text("Empty log.") }
				if text.utf8.count > Self.previewSize { Text("Showing the end of the log.").font(.footnote) }
				Text(verbatim: Self.preview(text))
					.font(.caption.monospaced()).privacySensitive()
			}
		} else if loaded == request, let files {
			if files.isEmpty { Text("No supported text logs found.") }
			ForEach(files) { entry in
				Button {
					file = entry
				} label: {
					VStack(alignment: .leading) {
						Text(verbatim: entry.filename)
						Text(ServerOperations.date(entry.lastWriteTime)).font(.caption)
					}.privacySensitive()
				}
			}
			Text("Open a log up to 2 MiB. The preview shows the last 16 KiB.").font(.footnote)
		}
	}

	private static let previewSize = 16 * 1024

	private static func preview(_ text: String) -> String {
		// Skip continuation bytes if the preview boundary splits a UTF-8 scalar.
		let suffix = text.utf8.suffix(previewSize).drop(while: { $0 & 0xC0 == 0x80 })
		return String(bytes: suffix, encoding: .utf8) ?? ""
	}

	private func load(_ query: Request) async {
		guard query == request, !Task.isCancelled else { return }
		let token = UUID()
		attempt = token
		loading = true
		loaded = nil
		summary = nil
		text = nil
		defer { if attempt == token { loading = false } }
		do {
			if let selected = query.file {
				let body = try await session.withClient { try await $0.logContents(selected) }
				let counts = try await AdminLogExport.summary(body)
				guard query == request, token == attempt, !Task.isCancelled else { return }
				text = body
				summary = counts
			} else if let kind {
				let result = try await session.withClient { try await $0.logFiles(kind) }
				guard query == request, token == attempt, !Task.isCancelled else { return }
				files = result
			} else {
				let result = try await session.withClient { try await $0.events(page: query.page, level: query.level) }
				guard query == request, token == attempt, !Task.isCancelled else { return }
				events = result
				summary = AdminLogExport.counts(result.records.compactMap(\.level))
			}
			loaded = query
		} catch {
			guard query == request, token == attempt, !Task.isCancelled else { return }
			switch error {
			case RadarrError.http(404) where query.file != nil: problem = .missing
			case RadarrError.http(404), RadarrError.unauthorized: problem = .unsupported
			default: problem = query.file == nil ? .unavailable : .log
			}
		}
	}
}
