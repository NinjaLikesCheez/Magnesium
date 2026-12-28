import SwiftUI

struct TorrentListRow: View {
	var torrent: TorrentListItem

	var body: some View {
		VStack(alignment: .leading, spacing: 5) {
			Text(torrent.name).font(.body.weight(.medium))
			if !torrent.label.isEmpty {
				Text(torrent.label).font(.subheadline).foregroundStyle(.secondary)
			}
			ProgressView(value: torrent.progress)
				.tint(torrent.progressColor)
				.accessibilityLabel(String(format: String(localized: "list.progress", bundle: .module), torrent.name))
			line(torrent.status, torrent.speed)
			line(torrent.progressText, torrent.ratioOrETA)
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.contentShape(Rectangle())
		.accessibilityElement(children: .combine)
	}

	private func line(_ left: String, _ right: String) -> some View {
		ViewThatFits(in: .horizontal) {
			HStack {
				Text(left).fixedSize()
				Spacer()
				Text(right).fixedSize()
			}
			VStack(alignment: .leading) {
				Text(left)
				if !right.isEmpty { Text(right) }
			}
		}
		.font(.subheadline.monospacedDigit())
		.foregroundStyle(.secondary)
	}
}
