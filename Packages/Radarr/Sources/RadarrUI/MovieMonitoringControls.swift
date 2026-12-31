import CommonUI
import RadarrAPI
import SwiftUI

extension MovieAvailability {
	var label: String {
		switch self {
		case .announced: "Announced"
		case .inCinemas: "In cinemas"
		case .released: "Released"
		}
	}
}

extension MovieSummary {
	var releaseStatus: String? {
		switch status {
		case "tba": "To be announced"
		case "deleted": "Deleted"
		default: status.flatMap(MovieAvailability.init(rawValue:))?.label
		}
	}
}

struct MonitoringButton: View {
	let movie: MovieSummary
	let edits: MovieEdits
	let compact: Bool

	var body: some View {
		if edits.saving.contains(movie.id) {
			ProgressView().frame(minWidth: 44, minHeight: 44).accessibilityLabel("Updating movie settings")
		} else if let monitored = movie.monitored {
			Button {
				Task { await edits.save(movie.id, change: .monitored(!monitored)) }
			} label: {
				HStack(spacing: 5) {
					Image(systemName: monitored ? "bookmark.fill" : "bookmark")
					if !compact { Text(monitored ? "Monitored" : "Unmonitored").font(.subheadline) }
				}.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
			}
			.accessibilityLabel(monitored ? "Stop monitoring \(movie.displayTitle)" : "Monitor \(movie.displayTitle)")
			.accessibilityValue(monitored ? "Monitored" : "Unmonitored")
			.disabled(edits.problems[movie.id] != nil || edits.removal?.selection.contains(movie.id) == true)
		}
	}
}

struct MovieMonitoringControls: View {
	let movie: MovieSummary
	let edits: MovieEdits

	var body: some View {
		Group {
			if let monitored = movie.monitored {
				Toggle("Monitor movie", isOn: Binding(get: { monitored }, set: { value in
					guard value != monitored else { return }
					Task { await edits.save(movie.id, change: .monitored(value)) }
				}))
			} else {
				LabeledContent("Monitoring", value: "Unknown")
			}
			if let current = movie.minimumAvailability.flatMap(MovieAvailability.init(rawValue:)) {
				Picker("Minimum availability", selection: Binding(get: { current }, set: { choice in
					guard current != choice else { return }
					Task { await edits.save(movie.id, change: .availability(from: current, to: choice)) }
				})) {
					ForEach(MovieAvailability.allCases, id: \.self) { Text($0.label).tag($0) }
				}
			} else {
				LabeledContent("Minimum availability", value: movie.minimumAvailability == nil ? "Unknown" : "Unsupported")
			}
		}
		.disabled(edits.saving.contains(movie.id) || edits.problems[movie.id] != nil)
		.disabled(edits.removal?.selection.contains(movie.id) == true)
		if edits.saving.contains(movie.id) { ProgressView("Updating movie settings") }
		MovieEditError(id: movie.id, edits: edits)
	}
}

struct MovieEditError: View {
	let id: Int
	let edits: MovieEdits

	var body: some View {
		if let problem = edits.problems[id] {
			ErrorPanelCard(error: problem, primaryButtonTitle: "Check Settings") {
				Task { await edits.check(id) }
			}.disabled(edits.saving.contains(id) || edits.removal?.selection.contains(id) == true)
		}
	}
}
