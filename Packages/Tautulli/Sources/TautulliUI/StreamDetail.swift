import SwiftUI
import TautulliAPI

public struct StreamDetail: View {
	private let stream: LiveStream
	private let client: TautulliClient?
	private let name: String
	private let current: () -> Bool
	@State private var update: StreamData?
	@State private var latestRequest = UUID()
	@State private var snapshotNote: String?

	public init(stream: LiveStream, client: TautulliClient?, name: String, current: @escaping () -> Bool = { false }) {
		self.stream = stream
		self.client = client
		self.name = name
		self.current = current
	}

	public var body: some View {
		let snapshot = stream.refreshed(with: update)
		List {
			Section(name) {
				Text(stream.title).font(.headline)
				Text("\(stream.viewer) · \(stream.player)")
				if let snapshotNote { Text(snapshotNote).foregroundStyle(.secondary) }
				if let client, let key = stream.ratingKey, let number = Int(key), number > 0 {
					MediaDestinations(client: client, key: key)
					NavigationLink("Compare with a Previous Play") {
						AudienceView(client: client) { HistoryView(client: client, name: name, stream: snapshot) }
					}
				}
			}
			Section("Reported playback") {
				LabeledContent("Decision", value: update?.decision ?? stream.decision)
				let original = stream.details
				if let video = update?.videoDecision ?? original.videoDecision { LabeledContent("Video", value: video) }
				if let audio = update?.audioDecision ?? original.audioDecision { LabeledContent("Audio", value: audio) }
				if let subs = update?.subtitleDecision ?? original.subtitleDecision { LabeledContent("Subtitles", value: subs) }
				if let decode = update?.hardwareDecode ?? original.hardwareDecode {
					LabeledContent("Hardware decoding", value: decode)
				}
				if let encode = update?.hardwareEncode ?? original.hardwareEncode {
					LabeledContent("Hardware encoding", value: encode)
				}
			}
			Section {
				ForEach(snapshot.details.comparisons) { row in
					VStack(alignment: .leading) {
						Text(row.id).font(.headline)
						LabeledContent("Source", value: row.source ?? "Not reported")
						LabeledContent("Playback", value: row.playback ?? "Not reported")
						if row.changed { Label("Changed", systemImage: "arrow.right").font(.caption) }
					}
				}
			} header: {
				Text("Source and playback")
			} footer: {
				Text("Differences show what changed. They don’t establish why Plex chose this playback mode.")
			}
			if let client, stream.canStop, current() {
				StopSection(stream: stream, client: client, name: name, current: current)
			}
		}
		.navigationTitle("Stream details")
		.task { await load() }
		.refreshable { await load() }
	}

	@MainActor private func load() async {
		guard let client else { return }
		let token = UUID()
		latestRequest = token
		do {
			let result = try await client.streamData(for: stream)
			guard latestRequest == token, !Task.isCancelled else { return }
			if let result {
				update = stream.details.merging(update).merging(result)
				snapshotNote = nil
			} else {
				snapshotNote = "Session no longer available. Showing the last snapshot."
			}
		} catch is CancellationError {
			return
		} catch {
			guard latestRequest == token, !Task.isCancelled else { return }
			snapshotNote = "Showing the last snapshot. Pull to refresh."
		}
	}
}
