import Common
import SwiftUI

extension TorrentDetailView {
	struct HeaderView: View {
		@Environment(TorrentManager.self) var torrentManager
		@Environment(TorrentDetailView.Model.self) private var model

		var torrent: StandardTorrent

		@State private var busy = false
		@State private var showingRemoveConfirmation = false

		var body: some View {
			VStack(alignment: .leading) {
				Text(torrent.name)
					.font(.headline)
					.fontWeight(.bold)

				if torrent.label != "" {
					Text(torrent.label)
						.font(.subheadline)
						.foregroundStyle(.secondary)
				}

				ProgressView(value: torrent.progress)
					.tint(torrent.state.progressColor)
					.accessibilityLabel("Progress for \(torrent.name)")

				Text(torrent.state.localizedString)
					.font(.subheadline)
					.foregroundStyle(.secondary)

				buttons
			}
		}

		var buttons: some View {
			VStack {
				HStack {
					pauseResumeButton

					removeButton
				}
				.disabled(busy)

				copyFolderButton
			}
		}

		var pauseResumeButton: some View {
			Button {
				guard !busy else { return }
				busy = true
				let pause = torrent.isActive
				Task {
					defer { busy = false }
					do throws(TorrentClientError) {
						pause
							? try await torrentManager.pause([torrent]) : try await torrentManager.resume([torrent])
					} catch {
						model.present(error, operation: pause ? .pause : .resume)
					}
				}
			} label: {
				Label(torrent.isActive ? "Pause" : "Resume", systemImage: torrent.isActive ? "pause.fill" : "play.fill")
					.labelStyle(.iconOnly)
					.frame(maxWidth: .infinity)
			}
			.backport.glassButtonStyle()
		}

		var removeButton: some View {
			Button {
				showingRemoveConfirmation = true
			} label: {
				Label("Remove Torrent", systemImage: "trash.fill").labelStyle(.iconOnly)
					.foregroundStyle(.red)
					.frame(maxWidth: .infinity)
			}
			.backport.glassButtonStyle()
			.confirmationDialog(
				"Remove Torrent",
				isPresented: $showingRemoveConfirmation,
				titleVisibility: .visible
			) {
				Button("Remove Torrent, Keep Files", role: .destructive) { remove(data: false) }
				Button("Remove Torrent and Delete Files", role: .destructive) { remove(data: true) }
				Button("Cancel", role: .cancel) {}
			} message: {
				Text("Remove \(torrent.name) from \(torrentManager.serverName)?")
			}
		}

		private func remove(data: Bool) {
			guard !busy else { return }
			busy = true
			Task {
				defer { busy = false }
				do throws(TorrentClientError) {
					try await torrentManager.delete([torrent], removeData: data)
				} catch {
					model.present(error, operation: data ? .deleteWithData : .delete)
				}
			}
		}

		var copyFolderButton: some View {
			Button {
				UIPasteboard.general.string = torrent.downloadPath
			} label: {
				HStack {
					Image(systemName: "document.on.document")
					Text("Copy Download Folder")
				}
				.frame(maxWidth: .infinity)
			}
			.backport.glassButtonStyle()
		}
	}
}
