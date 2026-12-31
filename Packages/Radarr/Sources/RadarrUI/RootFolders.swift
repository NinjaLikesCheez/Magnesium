import CommonUI
import RadarrAPI
import SwiftUI

/// Push with `selection` from a movie form. Resolve the choice again with `validate` before submitting.
struct RootFolders: View {
	@Bindable var model: Model
	let name: String
	var selection: Binding<Choice?>?
	@Environment(\.dismiss) private var dismiss
	@State private var removal: RootFolder?
	@State private var browsing = false
	@State private var retry = UUID()

	var body: some View {
		List {
			Section {
				if model.busy { ProgressView("Checking folders…") }
				if model.stale || (model.items == nil && !model.busy) {
					Button(model.items == nil ? "Retry" : "Showing previous folders. Refresh", systemImage: "arrow.clockwise") {
						retry = UUID()
					}.disabled(model.busy)
				}
				if model.unresolved {
					Text("The last change is unconfirmed. Review the list before continuing.")
					Button("I’ve Reviewed the List") { model.acknowledge() }.disabled(model.stale || model.busy)
				}
				if model.items?.isEmpty == true { Text("No root folders configured") }
				Button(browsing ? "Close Browser" : "Add Root Folder", systemImage: browsing ? "xmark" : "folder.badge.plus") {
					browsing.toggle()
				}.disabled(!browsing && !model.ready)
			} header: {
				Text(verbatim: name).textCase(nil)
			}
			if browsing {
				FolderBrowser(model: model, adding: true) { path in
					Button("Add \(path)", systemImage: "plus") {
						Task {
							await model.add(path)
							if model.problem == nil || model.unresolved { browsing = false }
						}
					}.disabled(!model.ready)
				}
			}
			ForEach(model.items ?? []) { root in
				Section {
					folder(root)
					if let folders = root.unmappedFolders, root.accessible {
						DisclosureGroup("Unmapped folders (\(folders.count))") {
							ForEach(Array(folders.enumerated()), id: \.offset) { _, folder in
								Text(verbatim: folder.relativePath ?? folder.name ?? folder.path ?? "Unnamed folder")
							}
						}.disabled(folders.isEmpty)
					}
					Button("Remove Root Folder", role: .destructive) { removal = root }
						.accessibilityLabel("Remove root folder \(root.path)")
						.disabled(!model.ready)
				}
			}
			#if !os(iOS)
				if let problem = model.problem { errorCard(problem) }
			#endif
		}
		.navigationTitle(selection == nil ? "Root Folders" : "Choose Root Folder")
		.toolbar {
			Button("Refresh folders", systemImage: "arrow.clockwise") { retry = UUID() }.disabled(model.busy)
		}
		.task(id: retry) { await model.refresh() }
		.refreshable { await model.refresh() }
		.onChange(of: model.items?.map(\.id)) { clearInvalidChoice() }
		.onChange(of: model.busy) { clearInvalidChoice() }
		.confirmationDialog(
			"Remove root folder from \(name)?",
			isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
			titleVisibility: .visible, presenting: removal
		) { root in
			Button("Remove Root Folder", role: .destructive) { Task { await model.remove(root) } }
		} message: { root in
			Text("\(root.path) will no longer be a library destination. This won’t move or delete files.")
		}
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
	}

	private func clearInvalidChoice() {
		if model.ready, let choice = selection?.wrappedValue, model.resolve(choice) == nil {
			selection?.wrappedValue = nil
		}
	}

	private func errorCard(_ problem: Model.Problem) -> some View {
		ErrorPanelCard(error: problem) { model.problem = nil }
	}

	@ViewBuilder private func folder(_ root: RootFolder) -> some View {
		let summary = VStack(alignment: .leading, spacing: 6) {
			Label(root.path, systemImage: "folder").font(.headline)
			Group {
				if !root.accessible {
					Label("Inaccessible", systemImage: "exclamationmark.triangle")
				} else if let bytes = root.freeSpace, bytes >= 0 {
					Text("\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) free")
				} else {
					Text("Free space unknown")
				}
			}.font(.subheadline).foregroundStyle(.secondary)
		}.accessibilityElement(children: .combine)
		if let selection, let choice = model.choice(for: root) {
			Button {
				selection.wrappedValue = choice
				dismiss()
			} label: {
				HStack {
					summary
					if selection.wrappedValue == choice { Image(systemName: "checkmark") }
				}
			}.accessibilityAddTraits(selection.wrappedValue == choice ? .isSelected : [])
		} else {
			summary
		}
	}
}

extension RootFolders {
	struct BrowserState {
		var draft = ""
		private(set) var path = ""
		private(set) var request = UUID()
		private(set) var loading = true
		private var result: DirectoryListing?

		var matchesDraft: Bool { draft.utf8.elementsEqual(path.utf8) }
		var listing: DirectoryListing? { matchesDraft ? result : nil }

		mutating func browse(_ target: String) {
			draft = target
			path = target
			result = nil
			loading = true
			request = UUID()
		}

		mutating func finish(_ listing: DirectoryListing?, for request: UUID) {
			guard request == self.request else { return }
			result = listing
			loading = false
		}
	}
}

struct FolderBrowser<Action: View>: View {
	let model: RootFolders.Model
	let adding: Bool
	@ViewBuilder let action: (String) -> Action
	@State private var browser = RootFolders.BrowserState()

	var body: some View {
		Section {
			TextField("Server path", text: $browser.draft).autocorrectionDisabled()
				#if os(iOS) || os(visionOS)
					.textInputAutocapitalization(.never)
				#endif
				.onSubmit { browser.browse(browser.draft) }
			Button("Browse", systemImage: "folder") { browser.browse(browser.draft) }
			if browser.loading && browser.matchesDraft {
				ProgressView("Browsing…")
			} else if let listing = browser.listing {
				if let parent = listing.parent {
					Button("Parent Folder", systemImage: "arrow.up") { browser.browse(parent) }
				} else if !browser.path.isEmpty {
					Button("Server Folders", systemImage: "server.rack") { browser.browse("") }
				}
				if !browser.path.isEmpty { action(browser.path) }
				ForEach(listing.directories) { entry in
					Button(entry.name ?? entry.path, systemImage: "folder") { browser.browse(entry.path) }
				}
				if listing.directories.isEmpty { Text("No visible folders. This location may be empty or inaccessible.") }
			}
		} header: {
			Text("Browse Radarr")
		} footer: {
			if adding {
				Text("Browse a server path, then add it. Radarr checks that the folder exists and is writable.")
			} else {
				Text("Choose a folder on Radarr to preview files without importing them.")
			}
		}
		.disabled(model.busy)
		.task(id: browser.request) { [request = browser.request, path = browser.path] in
			do {
				let result = try await model.folders(at: path)
				guard !Task.isCancelled else { return }
				browser.finish(result, for: request)
			} catch {
				guard !Task.isCancelled, request == browser.request else { return }
				browser.finish(nil, for: request)
				if browser.matchesDraft { model.problem = .browse }
			}
		}
	}
}
