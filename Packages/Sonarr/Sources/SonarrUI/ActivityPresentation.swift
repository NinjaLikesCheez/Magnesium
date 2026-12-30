import CommonArrUI
import SonarrAPI
import SwiftUI

extension QueueEntry {
	var artworkID: Int? {
		guard let key = series?.id ?? seriesId, key > 0 else { return nil }
		return key
	}
	var heading: String { series?.title ?? title ?? "Unmatched release" }
	private var bytes: ActivityBytes { ActivityBytes(total: size, remaining: sizeleft) }
	var downloadSize: Int64? { bytes.total }
	var downloadedBytes: Int64? { bytes.completed }
	var downloadMessages: [String] {
		let notices = (statusMessages ?? []).map { notice in
			([notice.title].compactMap { $0 } + (notice.messages ?? [])).filter { !$0.isEmpty }.joined(separator: "\n")
		}
		let messages = ([errorMessage].compactMap { $0 } + notices).filter { !$0.isEmpty }
		guard messages.isEmpty else { return messages }
		if status == "downloadClientUnavailable" { return ["The download client is unavailable."] }
		switch trackedDownloadState {
		case "importBlocked": return ["Sonarr couldn’t import this download."]
		case "failedPending", "failed": return ["Sonarr reported a failed download."]
		default: return []
		}
	}
	var needsAttention: Bool {
		status == "failed" || status == "warning" || trackedDownloadStatus == "warning"
			|| trackedDownloadStatus == "error" || !downloadMessages.isEmpty
	}
	var downloadFacts: [String] {
		let qualityName = quality?.quality?.name
		return [context, context == qualityName ? nil : qualityName, downloadClient].compactMap { $0 }
			.filter { !$0.isEmpty && $0 != heading }
	}
	var context: String? {
		if let episode { return episode.activityTitle(type: series?.seriesType) }
		if let seasonNumber { return seasonNumber == 0 ? "Specials" : "Season \(seasonNumber)" }
		return artworkID == nil ? "Unmatched release" : quality?.quality?.name
	}
}
extension Episode {
	func activityTitle(type: String?) -> String {
		[numbering(type: type), title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
	}
}

struct ActivityCover: View {
	let id: Int?
	let library: Library
	var body: some View {
		if let id {
			Poster(id: id, library: library)
		} else {
			ActivityPlaceholder()
		}
	}
}

struct ActivityRow<Content: View>: View {
	let id: Int?
	let library: Library
	let title: String
	let subtitle: String?
	@ViewBuilder let content: () -> Content
	var body: some View {
		CommonArrUI.ActivityRow(title: title, subtitle: subtitle) {
			ActivityCover(id: id, library: library)
		} content: { content() }
	}
}

struct ActivityHeader: View {
	let id: Int?
	let library: Library
	let title: String
	let facts: [String?]
	var overview: String?
	@State private var artwork: CGImage?
	@Environment(\.scenePhase) private var phase
	var body: some View {
		CommonArrUI.ActivityHeader(title: title, facts: facts, overview: overview) {
			if let artwork { Image(decorative: artwork, scale: 1).resizable().scaledToFill() }
		} poster: {
			ActivityCover(id: id, library: library)
		}
		.task(id: phase == .active ? id : nil) {
			guard phase == .active, let id else { return }
			let image = try? await library.covers.image(id, client: library.client, kind: .fanart)
			if !Task.isCancelled { artwork = image }
		}
	}
}

typealias ActivityFilters = CommonArrUI.ActivityFilters
typealias SortDirection = CommonArrUI.ActivitySortDirection
