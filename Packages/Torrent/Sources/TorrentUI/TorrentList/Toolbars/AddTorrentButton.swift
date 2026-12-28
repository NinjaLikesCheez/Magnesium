//
//  AddTorrentButton.swift
//  Magnesium
//
//  Created by ninji on 09/04/2025.
//

import Common
import SwiftUI
import UniformTypeIdentifiers

struct AddTorrentButton: View {
	@Environment(TorrentManager.self) private var torrentManager
	@Environment(TorrentPreferences.self) private var preferences
	@Environment(TorrentListView.Model.self) private var model

	@State private var showAddTorrentConfirmation = false
	@State private var showingLinkInput = false
	@State private var showingFileImporter = false
	@State private var linkInput = ""
	@State private var clipboardMagnet: String?

	var body: some View {
		Button {
			addTorrentAction()
		} label: {
			Label(String(localized: "action.add-torrent", bundle: .module), systemImage: "plus")
		}
		.confirmationDialog(
			String(localized: "action.add-torrent", bundle: .module),
			isPresented: $showAddTorrentConfirmation,
			titleVisibility: .visible
		) {
			confirmationDialogButtons
		} message: {
			Text("How would you like to add the torrent?")
		}
		.alert("Enter a URL", isPresented: $showingLinkInput) {
			alertContent
		} message: {
			Text("This can either be a link to a torrent or a magnet link")
		}
		.fileImporter(
			isPresented: $showingFileImporter,
			allowedContentTypes: UTType(filenameExtension: "torrent").map { [$0] } ?? [.data],
			allowsMultipleSelection: true
		) { result in
			handleFileImporterResult(result)
		}
	}

	@ViewBuilder
	private var confirmationDialogButtons: some View {
		if let clipboardMagnet {
			Button("Use Copied Magnet") {
				linkInput = clipboardMagnet
				showingLinkInput = true
			}
		}
		Button("Add Link") {
			linkInput = ""
			showingLinkInput = true
		}

		Button("Add File") {
			showingFileImporter = true
		}
	}

	@ViewBuilder
	private var alertContent: some View {
		TextField("magnet:?xt=urn:btih:", text: $linkInput)

		Button("Cancel", role: .cancel) {}

		Button("Add") {
			let link = linkInput
			Task {
				do throws(TorrentClientError) {
					try await torrentManager.addLink(link)
				} catch {
					model.present(error, operation: .addLink)
				}
			}
		}
		.disabled(TorrentSource(link: linkInput) == nil)
	}

	private func addTorrentAction() {
		clipboardMagnet = nil
		if preferences.automaticallyLookForMagnetLinks, let text = UIPasteboard.general.string {
			if case .magnet = TorrentSource(link: text) {
				clipboardMagnet = text
			}
		}
		showAddTorrentConfirmation = true
	}

	private func handleFileImporterResult(_ result: Result<[URL], any Error>) {
		switch result {
		case .success(let urls):
			Task {
				let failures = await torrentManager.importFiles(urls)
				if !failures.isEmpty {
					model.presentFileImport("Could not import " + failures.joined(separator: ", "))
				}
			}
		case .failure(let error):
			model.presentFileImport(error.localizedDescription)
		}
	}
}
