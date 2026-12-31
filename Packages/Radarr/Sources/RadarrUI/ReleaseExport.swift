#if !os(tvOS)
	import Common
	import CommonUI
	import SwiftUI
	import UniformTypeIdentifiers

	struct ReleaseExport: View {
		struct Snapshot: Identifiable {
			let id = UUID()
			let rows: [ReleaseEvent]
			let zone: TimeZone
			let now: Date
		}

		private enum Problem: VisualError, Identifiable {
			case save
			var id: Self { self }
			var title: String { "Calendar not saved" }
			var systemName: String { "exclamationmark.triangle" }
			var subtitle: String { "Choose a writable folder and try again." }
		}

		let snapshot: Snapshot
		@Environment(\.dismiss) private var dismiss
		@State private var includeTitles = false
		@State private var exporting = false
		@State private var document: Document?
		@State private var problem: Problem?

		var body: some View {
			NavigationStack {
				Form {
					Section {
						LabeledContent("Filtered releases", value: snapshot.rows.count.formatted())
						if let first = snapshot.rows.first, let last = snapshot.rows.last {
							LabeledContent("First release") { Text(first.day, style: .date) }
							LabeledContent("Last release") { Text(last.day, style: .date) }
						}
						Toggle("Include Movie Titles", isOn: $includeTitles)
					} footer: {
						Text("Anyone with this file can read the dates, release types and any titles you include. "
							+ "This snapshot won’t update. It contains no subscription link.")
					}
					Button("Save .ics File") {
						document = Document(data: ReleaseICS.snapshot(
							snapshot.rows, timeZone: snapshot.zone, now: snapshot.now, includeTitles: includeTitles))
						exporting = true
					}
					#if !os(iOS)
						if let problem { errorCard(problem) }
					#endif
				}
				.navigationTitle("Private Calendar")
				.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
				.fileExporter(
					isPresented: $exporting, document: document, contentType: Document.type, defaultFilename: "Releases.ics"
				) { result in
					switch result {
					case .success: dismiss()
					case .failure: problem = .save
					}
				}
				#if os(iOS)
					.panel(item: $problem) { errorCard($0) }
				#endif
			}
		}

		private func errorCard(_ error: Problem) -> some View {
			ErrorPanelCard(error: error) { problem = nil }
		}
	}

	private struct Document: FileDocument {
		static let type = UTType(filenameExtension: "ics") ?? .data
		static var readableContentTypes: [UTType] { [type] }
		let data: Data
		init(data: Data) { self.data = data }
		init(configuration: ReadConfiguration) throws {
			guard let contents = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
			data = contents
		}
		func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
			FileWrapper(regularFileWithContents: data)
		}
	}
#endif
