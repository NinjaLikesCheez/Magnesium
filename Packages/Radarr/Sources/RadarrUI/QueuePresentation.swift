import CommonArrUI
import Foundation
import RadarrAPI

extension QueueItem {
	var matchedID: Int? {
		guard let key = movieId ?? movie?.id, key > 0, Int32(exactly: key) != nil,
			movie == nil || movie?.id == key else { return nil }
		return key
	}

	var heading: String {
		if matchedID != nil, let name = movie?.title, !name.isEmpty { return name }
		if let title, !title.isEmpty { return title }
		return matchedID == nil ? "Unmatched download" : "Untitled movie"
	}

	var facts: [String] {
		[matchedID == nil ? "Unmatched" : movie?.year.map(String.init), quality?.quality?.name, downloadClient]
			.compactMap { $0 }.filter { !$0.isEmpty }
	}

	var stateLabel: String {
		switch trackedDownloadState {
		case "importBlocked": return "Import blocked"
		case "importPending": return "Waiting to import"
		case "importing": return "Importing"
		case "imported": return "Imported"
		case "failedPending", "failed": return "Download failed"
		case "ignored": return "Ignored"
		default: break
		}
		switch status {
		case "delay": return "Delayed"
		case "fallback": return "Fallback release"
		case "downloadClientUnavailable": return "Download client unavailable"
		case "queued", "paused", "downloading", "completed", "failed", "warning": return status?.capitalized ?? ""
		default: return "Unknown status"
		}
	}

	var messages: [String] {
		let notices = (statusMessages ?? []).flatMap { [$0.title].compactMap { $0 } + ($0.messages ?? []) }
		return ([errorMessage].compactMap { $0 } + notices).filter { !$0.isEmpty }
	}

	var needsAttention: Bool {
		["failed", "warning", "downloadClientUnavailable"].contains(status ?? "")
			|| ["warning", "error"].contains(trackedDownloadStatus ?? "")
			|| ["importBlocked", "failedPending", "failed"].contains(trackedDownloadState ?? "") || !messages.isEmpty
	}

	var bytes: ActivityBytes { ActivityBytes(total: size, remaining: sizeleft) }

	var progress: Double? {
		guard status == "downloading" || status == "paused",
			trackedDownloadState == nil || trackedDownloadState == "downloading",
			let completed = bytes.completed, let total = bytes.total else { return nil }
		return Double(completed) / Double(total)
	}

	var eta: String? {
		if let raw = estimatedCompletionTime, !raw.hasPrefix("0001-"),
			let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: raw.contains(".")).parse(raw) {
			return date.formatted(date: .abbreviated, time: .shortened)
		}
		guard let timeleft, !timeleft.isEmpty else { return nil }
		return timeleft
	}
}
