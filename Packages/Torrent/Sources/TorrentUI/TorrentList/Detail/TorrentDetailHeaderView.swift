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
					.accessibilityLabel(String(format: String(localized: "list.progress", bundle: .module), torrent.name))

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
				Label(
					torrent.isActive
						? String(localized: "action.pause", bundle: .module) : String(localized: "action.resume", bundle: .module),
					systemImage: torrent.isActive ? "pause.fill" : "play.fill"
				)
				.labelStyle(.iconOnly)
				.frame(maxWidth: .infinity)
			}
			.backport.glassButtonStyle()
		}

		var removeButton: some View {
			Button {
				showingRemoveConfirmation = true
			} label: {
				Label(String(localized: "action.remove-torrent", bundle: .module), systemImage: "trash.fill").labelStyle(
					.iconOnly
				)
				.foregroundStyle(.red)
				.frame(maxWidth: .infinity)
			}
			.backport.glassButtonStyle()
			.confirmationDialog(
				String(localized: "action.remove-torrent", bundle: .module),
				isPresented: $showingRemoveConfirmation,
				titleVisibility: .visible
			) {
				Button(String(localized: "detail.keep-files", bundle: .module), role: .destructive) { remove(data: false) }
				Button(String(localized: "detail.delete-files", bundle: .module), role: .destructive) { remove(data: true) }
				Button("Cancel", role: .cancel) {}
			} message: {
				Text(
					String(format: String(localized: "detail.remove", bundle: .module), torrent.name, torrentManager.serverName))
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
					Text(String(localized: "action.copy-folder", bundle: .module))
				}
				.frame(maxWidth: .infinity)
			}
			.backport.glassButtonStyle()
		}
	}
}
