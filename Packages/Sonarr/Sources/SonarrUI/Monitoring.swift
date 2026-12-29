import SonarrAPI
import SwiftUI

extension Library {
	// Publish only server-confirmed state. Never replay a write or trigger a search.
	@discardableResult
	func apply(_ change: MonitorChange, to id: Int, details: Details? = nil) async -> Bool {
		guard !monitorBusy else { return false }
		monitorBusy = true
		defer { monitorBusy = false }
		do {
			try await client.monitor(seriesID: id, change: change)
		} catch {
			if !(error is CancellationError) {
				monitorMessage = "Sonarr didn’t confirm the change. Refresh before trying again."
			}
			return false
		}
		monitoringRevision = UUID()
		do {
			async let fresh = client.details(id)
			if let details { details.loadRevision = UUID() }
			let series = try await fresh
			reconcile(series)
			details?.metadata = series
			details?.episodes = try await client.episodes(id).sorted {
				($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber)
			}
			return true
		} catch {
			monitorMessage = "Sonarr accepted the change but couldn’t refresh the details. Refresh to see the latest state."
			return true
		}
	}
}

struct Bookmark: View {
	let monitored: Bool
	let subject: String
	var mixed = false
	let action: () -> Void
	var body: some View {
		Button(action: action) {
			Image(systemName: mixed ? "minus.circle.fill" : monitored ? "bookmark.fill" : "bookmark")
				.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
		}.buttonStyle(.borderless)
			.accessibilityLabel((monitored ? "Unmonitor " : "Monitor ") + subject)
			.accessibilityValue(mixed ? "Partially monitored" : monitored ? "Monitored" : "Unmonitored")
	}
}

extension View {
	func monitorSwipe(_ monitored: Bool, enabled: Bool = true, action: @escaping () -> Void) -> some View {
		#if os(tvOS)
			self
		#else
			swipeActions(edge: .leading, allowsFullSwipe: true) {
				if enabled {
					Button(
						monitored ? "Unmonitor" : "Monitor", systemImage: monitored ? "bookmark.slash" : "bookmark.fill",
						action: action
					)
					.tint(monitored ? .orange : .blue)
				}
			}
		#endif
	}
}

struct SeriesTile: View {
	let show: Series
	let library: Library
	let grid: Bool
	private func toggle() {
		Task { await library.apply(.series(!show.monitored), to: show.id) }
	}
	var body: some View {
		Button {
			library.selected = show.id
		} label: {
			SeriesRow(show: show, model: library, grid: grid)
		}
		.buttonStyle(.plain)
		.overlay(alignment: .topTrailing) {
			Bookmark(monitored: show.monitored, subject: show.title, action: toggle)
				.background(.regularMaterial, in: Circle()).padding(4).disabled(library.monitorBusy)
		}
		#if !os(tvOS)
			.simultaneousGesture(
				DragGesture(minimumDistance: 30).onEnded { value in
					let offset = value.translation
					guard offset.width > 84, abs(offset.height) < offset.width / 3, !library.monitorBusy else { return }
					toggle()
				})
		#endif
	}
}

struct MonitoringMenu: View {
	let show: Series
	let busy: Bool
	let apply: (MonitorChange) -> Void
	@State private var preset: MonitorPreset?
	var body: some View {
		Menu {
			Button(show.monitored ? "Unmonitor Series" : "Monitor Series") { apply(.series(!show.monitored)) }
			Toggle(
				"Monitor New Seasons", isOn: Binding(get: { show.monitorNewItems != "none" }, set: { apply(.newSeasons($0)) }))
			Menu("Episode Presets") {
				ForEach(MonitorPreset.allCases, id: \.self) { option in Button(option.label) { preset = option } }
			}
		} label: {
			Label("Monitoring", systemImage: "bookmark")
		}
		.disabled(busy)
		.confirmationDialog(
			"Change monitoring for \(show.title)?",
			isPresented: Binding(get: { preset != nil }, set: { if !$0 { preset = nil } }), titleVisibility: .visible,
			presenting: preset
		) { option in
			Button(option.label) { apply(.preset(option)) }
		} message: { option in
			Text(option.explanation + " No files will be removed and no search will start.")
		}
	}
}
