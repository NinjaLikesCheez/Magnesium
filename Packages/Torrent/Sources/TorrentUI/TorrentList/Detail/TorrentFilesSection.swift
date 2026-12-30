import Common
import MagnesiumModule
import SwiftUI

struct TorrentFilesSection: View {
	@Environment(TorrentManager.self) var manager
	@Environment(TorrentDetailView.Model.self) private var model

	var torrent: StandardTorrent
	@State private var files: [StandardTorrentFile]?
	@State private var retry = 0

	var body: some View {
		Section("Files") {
			if let files {
				if files.isEmpty {
					Button(String(localized: "detail.retry-files", bundle: .module)) { retry += 1 }
				}
				ForEach(files) { file in
					HStack {
						VStack(alignment: .leading) {
							Text(file.path)
							Text(file.localizedProgress).font(.subheadline).foregroundStyle(.secondary)
						}
						Spacer()
						Button {
							UIPasteboard.general.string = file.fullPath(in: torrent.downloadPath)
						} label: {
							Label(
								String(format: String(localized: "detail.copy-path", bundle: .module), file.name),
								systemImage: "doc.on.doc"
							).labelStyle(.iconOnly)
						}
					}
				}
			} else {
				LoadingRows(Text("detail.loading-files", bundle: .module), layout: .text, count: 2)
			}
		}
		.task(id: retry) {
			files = nil
			do throws(TorrentClientError) {
				let result = try await manager.refreshFiles(for: torrent)
				guard !Task.isCancelled else { return }
				files = result.sorted { $0.index < $1.index }
			} catch {
				guard !Task.isCancelled else { return }
				files = []
				model.present(error, operation: .refreshFiles)
			}
		}
	}
}
