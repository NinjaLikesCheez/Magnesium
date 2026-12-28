import SonarrAPI
import SwiftUI

struct SeriesEditor: View {
	let library: Library
	let show: Series
	@State private var draft: SeriesEdit?
	@State private var roots: [RootFolder] = []
	@State private var tags: [Named] = []
	@State private var profiles: [Named] = []
	@State private var suggested = ""
	@State private var review = false
	@State private var busy = false
	@State private var message: String?
	@State private var locked = false
	@State private var moveChoice: Int?
	@State private var command: Int?
	@State private var savedPath: String?
	@Environment(\.dismiss) private var dismiss
	private var client: Client { library.client }
	var body: some View {
		Form {
			if let message { Text(message) }
			if let savedPath { LabeledContent("Saved path", value: savedPath) }
			if locked {
				Text("Check the files on the server before making another change.")
				Button("Reload Server Settings") { Task { await load() } }
			}
			if let draft {
				Group {
					Section(show.title) {
						Picker("Quality profile", selection: field("qualityProfileId")) {
							ForEach(profiles.compactMap(\.id), id: \.self) { id in
								Text(profiles.first { $0.id == id }?.name ?? "#\(id)").tag(String(id))
							}
						}
						Picker("Series type", selection: field("seriesType")) {
							ForEach(["standard", "anime", "daily"], id: \.self) { Text($0.capitalized).tag($0) }
						}
						toggle("monitored", "Monitor series")
						toggle("seasonFolder", "Season folders")
						Picker("New seasons", selection: field("monitorNewItems")) {
							Text("Monitor").tag("all")
							Text("Ignore").tag("none")
						}
						TagPicker(
							tags: tags,
							selection: Binding(
								get: { Set(draft.fields["tags"].items.compactMap(\.integer)) },
								set: { self.draft?.fields["tags"] = .list($0.sorted().map(Wire.int)) }), source: client)
					}
					pathSection(draft)
					Button("Review Changes") { review = true }
						.disabled(
							draft.changed.isEmpty || draft.fields["path"].string.isEmpty
								|| (draft.changed.contains("path") && moveChoice == nil)
						)
						.buttonStyle(.borderedProminent)
				}.disabled(locked)
			} else if !busy {
				Button("Retry") { Task { await load() } }
			}
			if busy { ProgressView() }
		}
		.navigationTitle("Edit Series")
		.disabled(busy).interactiveDismissDisabled(busy)
		.task { if draft == nil { await load() } }
		.task(id: command) { if let command { await track(command) } }
		.confirmationDialog(
			"Save \(show.title) on \(library.serverName)?", isPresented: $review, titleVisibility: .visible
		) {
			Button(moveChoice == 1 ? "Save and Move Files" : "Save Settings") { Task { await save() } }
		} message: {
			if let draft, draft.changed.contains("path") {
				Text(draft.original["path"].string + " → " + draft.fields["path"].string)
			} else {
				Text(draft?.changed.joined(separator: ", ") ?? "")
			}
		}
	}
	private func pathSection(_ value: SeriesEdit) -> some View {
		Section("Storage") {
			LabeledContent("Current", value: value.original["path"].string)
			TextField("Proposed server path", text: field("path")).autocorrectionDisabled()
				#if os(iOS) || os(visionOS)
					.textInputAutocapitalization(.never)
				#endif
			if !suggested.isEmpty {
				Menu("Choose Root Folder") {
					ForEach(roots) { root in
						Button(root.path) {
							let separator = root.path.contains("\\") ? "\\" : "/"
							field("path").wrappedValue = root.path + (root.path.hasSuffix(separator) ? "" : separator) + suggested
						}
					}
				}
			}
			if value.changed.contains("path") {
				Picker("Existing files", selection: $moveChoice) {
					Text("Choose").tag(Int?.none)
					Text("Update path only").tag(Optional(0))
					Text("Move files").tag(Optional(1))
				}
				Text("Path only leaves existing files where they are. A move runs as a separate server job.")
			}
		}
	}
	private func field(_ key: String) -> Binding<String> {
		Binding(
			get: { draft?.fields[key].string ?? "" },
			set: { value in
				if key == "path" { moveChoice = nil }
				draft?.fields[key] = key == "qualityProfileId" ? .int(Int(value) ?? 0) : .text(value)
			})
	}
	private func toggle(_ key: String, _ title: String) -> some View {
		Toggle(title, isOn: Binding(get: { draft?.fields[key].enabled == true }, set: { draft?.fields[key] = .flag($0) }))
	}
	private func load() async {
		guard !busy else { return }
		busy = true
		defer { busy = false }
		do {
			let value = try await client.editResource(show.id)
			guard value["id"].integer == show.id else { throw Failure.invalidResponse }
			draft = SeriesEdit(value)
			moveChoice = nil
			message = nil
			locked = false
			command = nil
			savedPath = nil
			profiles = (try? await client.profiles()) ?? []
			tags = (try? await client.tags()) ?? []
			roots = (try? await client.roots()) ?? []
			suggested = (try? await client.suggestedFolder(show.id)) ?? ""
		} catch { message = Problem(error).subtitle }
	}
	private func save() async {
		guard var draft, !busy, !locked else { return }
		draft.move = moveChoice == 1
		busy = true
		defer { busy = false }
		do {
			let result = try await client.editSeries(draft)
			if let fresh = result.current { library.reconcile(fresh) }
			savedPath = result.current?.path
			library.monitoringRevision = UUID()
			locked = true
			if !draft.moving && result.verified { dismiss(); return }
			message = result.verified ? "Settings saved. File move not verified." : "Settings not confirmed. Check Sonarr."
			command = result.command
		} catch Failure.validation(let issues) {
			message = issues.first?.errorMessage.map(HistoryEvent.safe) ?? "Check your settings."
		} catch { message = "Server state changed or is unavailable. Reload before trying again."; locked = true }
	}
	private func track(_ id: Int) async {
		for _ in 0..<20 {
			guard !Task.isCancelled, let job = try? await client.command(id) else { return }
			if !job.pending {
				let current = try? await client.details(show.id)
				savedPath = current?.path ?? savedPath
				if let current { library.reconcile(current) }
				let moved =
					job.status == "completed" && job.result != "unsuccessful" && current?.path == draft?.fields["path"].string
				message = moved ? "Move completed." : "Move failed or incomplete. Check server storage, then reload."
				return
			}
			do { try await Task.sleep(for: .seconds(3)) } catch { return }
		}
	}
}
