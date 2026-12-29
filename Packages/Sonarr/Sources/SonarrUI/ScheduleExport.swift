import SonarrAPI
import SwiftUI
import UniformTypeIdentifiers

struct TagPicker: View {
	let tags: [Named]
	@Binding var selection: Set<Int>
	var source: Client?
	@State private var fresh: [Named]?
	@State private var name = ""
	@State private var adding = false
	@State private var problem = false
	var body: some View {
		let tags = fresh ?? self.tags

		Group {
			Menu("Tags (\(selection.count))") {
				if source != nil { Button("Create Tag") { adding = true } }
				Button("All Tags") { selection.removeAll() }
				ForEach(tags.compactMap(\.id), id: \.self) { id in
					Toggle(
						tags.first { $0.id == id }?.label ?? "#\(id)",
						isOn: Binding(
							get: { selection.contains(id) },
							set: { enabled in
								if enabled { selection.insert(id) } else { selection.remove(id) }
							}))
				}
			}
		}.task { if let source { fresh = try? await source.tags() } }
			.alert("Create Tag", isPresented: $adding) {
				TextField("Label", text: $name)
				Button("Cancel", role: .cancel) {}
				Button("Create") { Task { await create() } }
			}
		if problem { Text("Check the tag name or refresh tags.") }
	}
	private func create() async {
		guard let source else { return }
		do {
			let label = try Catalog.label(name)
			try await source.writeCatalog(.tags, original: .null, value: .map(["label": .text(label)]))
			fresh = try await source.tags()
			if let id = fresh?.first(where: { $0.label == label })?.id { selection.insert(id) }
			problem = false; name = ""
		} catch { problem = true }
	}
}

#if !os(tvOS)
	struct ScheduleDocument: FileDocument {
		static var readableContentTypes: [UTType] { [UTType(filenameExtension: "ics") ?? .data] }
		let data: Data
		init(data: Data) { self.data = data }
		init(configuration: ReadConfiguration) throws {
			guard let data = configuration.file.regularFileContents else { throw Failure.invalidResponse }
			self.data = data
		}
		func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
			FileWrapper(regularFileWithContents: data)
		}
	}

	struct ScheduleExport: View {
		let model: Schedule
		@Environment(\.dismiss) private var dismiss
		@State private var options: FeedOptions
		@State private var document: ScheduleDocument?
		@State private var exporting = false
		@State private var request: UUID?
		@State private var message: String?
		init(model: Schedule) {
			self.model = model
			_options = State(initialValue: FeedOptions(filter: model.settings.filter))
		}
		var body: some View {
			NavigationStack {
				Form {
					Section {
						Stepper("Past days: \(options.pastDays)", value: $options.pastDays, in: 0...365)
						Stepper("Future days: \(options.futureDays)", value: $options.futureDays, in: 1...365)
					} footer: {
						Text(
							"This .ics file won’t update. Anyone with a copy can see your schedule."
						)
					}
					Section {
						Toggle("Show Unmonitored", isOn: $options.filter.unmonitored)
						Toggle("Premieres Only", isOn: $options.filter.premieresOnly)
						Toggle("All-Day Events", isOn: $options.allDay)
						TagPicker(tags: model.tags, selection: $options.filter.tags, source: model.client)
					}
					if let message { Text(message) }
					if request != nil {
						ProgressView("Preparing calendar")
					} else {
						Button("Save Calendar File") { request = UUID() }
					}
				}.disabled(request != nil)
					.navigationTitle("Export Calendar")
					.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
					.task(id: request) {
						guard request != nil else { return }
						defer { request = nil }
						message = nil
						do {
							let data = try await model.client.calendarFile(options)
							try Task.checkCancellation()
							document = ScheduleDocument(data: data)
							exporting = true
						} catch { if !Task.isCancelled { message = Problem(error).subtitle } }
					}
					#if os(iOS) || os(macOS) || os(visionOS)
						.fileExporter(
							isPresented: $exporting, document: document, contentType: UTType(filenameExtension: "ics") ?? .data,
							defaultFilename: "Sonarr.ics"
						) { result in
							switch result {
							case .success: dismiss()
							case .failure: message = "Could not save the calendar. Try another location."
							}
						}
					#endif
			}
		}
	}
#endif
