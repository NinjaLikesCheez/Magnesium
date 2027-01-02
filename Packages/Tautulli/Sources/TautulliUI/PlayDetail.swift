import CommonUI
import SwiftUI
import TautulliAPI

struct PlayDetail: View {
	let client: TautulliClient
	let play: Play
	let stream: LiveStream?
	@State private var details: StreamData?
	@State private var problem: Problem?
	@State private var request = UUID()

	var body: some View {
		List {
			Section {
				Text(play.title).font(.headline)
				Text(play.viewer)
				if let date = play.date { Text(date.formatted()) }
				if let key = play.ratingKey { MediaDestinations(client: client, key: key) }
			}
			if let problem {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") { request = UUID() }
			} else if details == nil {
				ProgressView("Loading recorded details")
			}
			let previous = play.details.merging(details)
			Section {
				ForEach(rows(previous)) { row in
					VStack(alignment: .leading, spacing: 6) {
						Text(row.id).font(.headline)
						HStack(alignment: .top) {
							if stream != nil { column("Snapshot", row.snapshot) }
							column("Recorded", row.recorded)
						}
					}
				}
			} footer: {
				Text("Missing values are not evidence of direct play.")
			}
			if let stream {
				let summary = Self.summary(stream: stream, play: play, details: previous)
				Section("Anonymous preview") {
					Text(summary)
					ShareLink(item: summary) { Label("Share Summary", systemImage: "square.and.arrow.up") }
				}
			}
		}
		.navigationTitle(stream == nil ? "Recorded Play" : "Compare Plays")
		.task(id: request) {
			problem = nil
			do {
				let result = try await client.historicalDetails(play)
				if !Task.isCancelled { details = result }
			} catch {
				if !Task.isCancelled { problem = Problem(error) }
			}
		}
	}

	private func column(_ title: String, _ value: String?) -> some View {
		VStack(alignment: .leading) {
			Text(title).font(.caption).foregroundStyle(.secondary)
			Text(value ?? "Not reported")
		}.frame(maxWidth: .infinity, alignment: .leading)
	}

	private struct Row: Identifiable {
		let id: String
		let snapshot: String?
		let recorded: String?
	}

	private func rows(_ previous: StreamData) -> [Row] {
		let current = stream?.details
		return [
			Row(id: "Player", snapshot: stream?.player, recorded: play.player),
			Row(id: "Network", snapshot: stream?.location, recorded: play.location),
			Row(id: "Decision", snapshot: current?.decision, recorded: previous.decision),
			Row(id: "Video", snapshot: current?.videoDecision, recorded: previous.videoDecision),
			Row(id: "Audio", snapshot: current?.audioDecision, recorded: previous.audioDecision),
			Row(id: "Subtitles", snapshot: current?.subtitleDecision, recorded: previous.subtitleDecision),
			Row(
				id: "Bitrate (kbps)", snapshot: current?.playbackBitrate.map(String.init),
				recorded: previous.playbackBitrate.map(String.init)),
		]
	}

	// Only local labels and decoded numbers may cross the share boundary, never server text.
	static func summary(stream: LiveStream, play: Play, details: StreamData) -> String {
		func line(_ data: StreamData, _ location: String) -> String {
			let network = ["LAN", "WAN"].contains(location) ? location : "Unknown network"
			let decision = data.decision ?? "Unknown"
			let rate = data.playbackBitrate.map { "\($0) kbps" } ?? "Unknown bitrate"
			let video = data.videoDecision ?? "unknown"
			let audio = data.audioDecision ?? "unknown"
			return "\(network), \(decision), \(rate), video: \(video), audio: \(audio)"
		}
		return "Snapshot: \(line(stream.details, stream.location))\n"
			+ "Recorded: \(line(play.details.merging(details), play.location))"
	}
}
