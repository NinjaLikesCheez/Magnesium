import SonarrAPI
import SwiftUI

struct FolderPicker: View {
	let client: Client
	let choose: (String) -> Void
	@State private var draft = ""
	@State private var current = ""
	@State private var listing: DirectoryListing?
	@State private var failure: String?
	@State private var checking = false
	@Environment(\.dismiss) private var dismiss
	var body: some View {
		NavigationStack {
			List {
				Section("Path on Sonarr") {
					TextField("Server path", text: $draft).autocorrectionDisabled()
						#if os(iOS) || os(visionOS)
							.textInputAutocapitalization(.never)
						#endif
						.onSubmit { current = draft }
					Button("Browse") { current = draft }
				}
				if let failure { Text(failure).foregroundStyle(.secondary) }
				if let listing {
					Section {
						if !current.isEmpty { Button("Parent Folder", systemImage: "arrow.up") { visit(listing.parent ?? "") } }
						ForEach(listing.directories) { entry in
							Button {
								visit(entry.path)
							} label: {
								Label(entry.name ?? entry.path, systemImage: "folder").frame(minHeight: 44)
							}
						}
						if listing.directories.isEmpty { Text("No visible subfolders. The folder may be empty or inaccessible.") }
					} header: {
						Text(current.isEmpty ? "Server" : "Contents of " + current).textCase(nil)
					}
				} else if failure == nil {
					ProgressView()
				}
			}
			.disabled(checking)
			.navigationTitle("Choose Folder")
			.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
			.safeAreaInset(edge: .bottom) {
				Button {
					verify()
				} label: {
					Text("Use This Folder").frame(maxWidth: .infinity)
				}
				.buttonStyle(.borderedProminent).controlSize(.large).disabled(draft.isEmpty || checking).padding().background(
					.bar)
			}
			.task(id: current) {
				listing = nil; failure = nil
				do { let result = try await client.folders(current); try Task.checkCancellation(); listing = result } catch {
					if !Task.isCancelled { failure = "Could not browse this folder. Check the path and server permissions." }
				}
			}
		}
	}
	private func visit(_ path: String) { draft = path; current = path }
	private func verify() {
		let path = draft
		checking = true
		Task {
			defer { checking = false }
			do {
				guard try await client.isFolder(path) else { failure = "Choose a folder rather than a file."; return }
				choose(path); dismiss()
			} catch { failure = "Sonarr could not check this path." }
		}
	}
}

struct RootFoldersView: View {
	let client: Client
	@State private var folders: [RootFolder] = []
	@State private var candidate = ""
	@State private var selection: RootFolder?
	@State private var affected: [Series] = []
	@State private var browsing = false
	@State private var busy = false
	@State private var errorText: String?
	@State private var confirming = false
	var body: some View {
		List {
			if let errorText { Text(errorText).foregroundStyle(.red) }
			Section("Register Folder") {
				Button("Browse Server", systemImage: "folder") { browsing = true }
				if !candidate.isEmpty {
					Text(candidate)
					Button("Add Root Folder") { Task { await change(nil) } }.buttonStyle(.borderedProminent)
				}
			}
			ForEach(folders) { root in
				Section {
					Text(root.path).font(.headline)
					if root.accessible == false { Label("Inaccessible", systemImage: "exclamationmark.triangle") }
					if let bytes = root.freeSpace { LabeledContent("Free space", value: bytes, format: .byteCount(style: .file)) }
					if let items = root.unmappedFolders, !items.isEmpty {
						DisclosureGroup("Unmapped folders (\(items.count))") { ForEach(items) { Text($0.path) } }
					}
					Button("Remove Registration", role: .destructive) { Task { await review(root) } }
				}
			}
		}
		.disabled(busy)
		.overlay { if busy { ProgressView() } }
		.navigationTitle("Root Folders")
		.task { await refresh() }
		.refreshable { await refresh() }
		.sheet(isPresented: $browsing) { FolderPicker(client: client) { candidate = $0 } }
		.sheet(item: $selection) { root in
			NavigationStack {
				List {
					Text(root.path)
					Text("Removes only the root registration. Existing series and files stay on disk.")
					Section("Series using this folder (\(affected.count))") { ForEach(affected) { Text($0.title) } }
					Button("Remove Registration", role: .destructive) { confirming = true }
				}
				.navigationTitle("Review Removal")
				.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { selection = nil } } }
				.confirmationDialog("Remove this root registration?", isPresented: $confirming, titleVisibility: .visible) {
					Button("Remove Registration", role: .destructive) {
						selection = nil; Task { await change(root) }
					}
					Button("Cancel", role: .cancel) {}
				} message: {
					Text(root.path)
				}
			}
		}
	}
	private func review(_ root: RootFolder) async {
		guard !busy else { return }
		busy = true; defer { busy = false }
		do { affected = try await client.series().filter(root.contains); selection = root } catch {
			errorText = "Could not check affected series. No changes were made."
		}
	}
	private func refresh() async {
		do { folders = try await client.roots(); errorText = nil } catch {
			if !Task.isCancelled { errorText = "Could not refresh root folders. Pull to retry." }
		}
	}
	private func change(_ root: RootFolder?) async {
		guard !busy else { return }
		busy = true; defer { busy = false }
		do {
			if let root {
				try await client.unregisterRoot(root.id)
			} else {
				try await client.registerRoot(candidate); candidate = ""
			}
			await refresh()
		} catch Failure.validation(let fields) {
			errorText = fields.map {
				$0.errorMessage.map(HistoryEvent.safe) ?? "Check for duplicate or inaccessible folders."
			}.joined(separator: "\n")
		} catch {
			await refresh()
			errorText = "Change not confirmed. Check the folder list before retrying."
		}
	}
}
