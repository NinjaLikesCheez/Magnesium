import RadarrAPI
import SwiftUI

struct MovieFileSection: View {
	let file: MovieFile

	var body: some View {
		Section("Movie file") {
			field("Quality", file.quality?.quality?.name)
			field("Edition", file.edition)
			if let size = file.size, size >= 0 {
				LabeledContent("Size") { Text(size, format: .byteCount(style: .file)) }
			}
			field("Languages", file.languages?.compactMap(\.name).joined(separator: ", "))
			if let info = file.mediaInfo { media(info) }
			field("Custom formats", file.customFormats?.compactMap(\.name).joined(separator: ", "))
			if let score = file.customFormatScore { LabeledContent("Format score", value: score.formatted()) }
			if let path = file.path ?? file.relativePath, !path.isEmpty {
				VStack(alignment: .leading, spacing: 5) {
					Text("Path")
					Text(verbatim: path).font(.subheadline.monospaced()).foregroundStyle(.secondary)
						.fixedSize(horizontal: false, vertical: true)
				}.accessibilityElement(children: .combine).privacySensitive()
			}
		}
	}

	@ViewBuilder private func media(_ info: MovieFile.MediaInfo) -> some View {
		let video = [
			info.resolution, info.videoCodec, info.videoDynamicRangeType ?? info.videoDynamicRange,
			info.videoBitDepth.flatMap { $0 > 0 ? "\($0)-bit" : nil },
			info.videoFps.flatMap { $0 > 0 ? "\($0.formatted()) fps" : nil },
		]
		field("Video", joined(video))
		field("Duration", info.runTime)
		if let streams = info.audioStreams, !streams.isEmpty {
			ForEach(streams.indices, id: \.self) { index in
				let stream = streams[index]
				field("Audio", joined([stream.language, stream.codec, stream.profile, stream.channels?.formatted()]))
			}
		} else {
			field("Audio", joined([info.audioLanguages, info.audioCodec, info.audioChannels?.formatted()]))
		}
		if let streams = info.subtitleStreams, !streams.isEmpty {
			field("Subtitles", streams.map { joined([$0.language, $0.format, $0.title]) }.joined(separator: ", "))
		} else {
			field("Subtitles", info.subtitles)
		}
	}

	private func joined(_ items: [String?]) -> String {
		items.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
	}

	@ViewBuilder private func field(_ label: String, _ value: String?) -> some View {
		if let value, !value.isEmpty { LabeledContent(label, value: value) }
	}
}
