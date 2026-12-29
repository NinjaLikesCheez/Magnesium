import SonarrAPI
import SwiftUI

struct PendingMonitor {
	let change: MonitorChange
	let task: Task<Bool, Never>

	func overlaps(_ other: MonitorChange) -> Bool {
		switch (change, other) {
		case (.series, .series), (.newSeasons, .newSeasons), (.preset, .preset): true
		case (.season(let pending, _), .season(let requested, _)): pending == requested
		case (.episodes(let pending, _), .episodes(let requested, _)): !pending.isDisjoint(with: requested)
		default: false
		}
	}
}

extension Library {
	func isMonitoring(_ id: Int, _ change: MonitorChange) -> Bool {
		monitoring[id]?.contains { $0.overlaps(change) } == true
	}

	func monitoringOptionsBusy(_ id: Int) -> Bool {
		monitoring[id]?.contains {
			switch $0.change {
			case .newSeasons, .preset: true
			default: false
			}
		} == true
	}

	// Season updates replace the entire series. Read fresh state after the preceding write finishes.
	@discardableResult
	func apply(_ change: MonitorChange, to id: Int, details: Details? = nil) async -> Bool {
		guard !isMonitoring(id, change), !Task.isCancelled else { return false }
		let previous = monitoring[id]?.last?.task
		let task = Task {
			_ = await previous?.value
			return await commit(change, to: id, details: details)
		}
		monitoring[id, default: []].append(PendingMonitor(change: change, task: task))
		return await task.value
	}

	// Publish only server-confirmed state. Never replay a write or trigger a search.
	private func commit(_ change: MonitorChange, to id: Int, details: Details?) async -> Bool {
		// Live reloads must not publish half of the new row while the bookmark is spinning.
		details?.updatingMonitoring = true
		defer {
			details?.updatingMonitoring = false
			monitoring[id]?.removeFirst()
			if monitoring[id]?.isEmpty == true { monitoring[id] = nil }
		}
		do {
			try await client.monitor(seriesID: id, change: change)
		} catch {
			if !(error is CancellationError) {
				monitorMessage = "Sonarr didn’t confirm the change. Refresh before trying again."
			}
			return false
		}
		details?.loadRevision = UUID()
		defer { monitoringRevision = UUID() }
		do {
			let (series, episodes) = try await refreshedMonitoring(id, includeEpisodes: details != nil)
			// Publish both responses and finish the action without another suspension.
			reconcile(series)
			details?.metadata = series
			details?.episodes = episodes
			return true
		} catch {
			monitorMessage = "Sonarr accepted the change but couldn’t refresh the details. Refresh to see the latest state."
			return true
		}
	}

	private func refreshedMonitoring(_ id: Int, includeEpisodes: Bool) async throws -> (Series, [Episode]?) {
		async let series = client.details(id)
		guard includeEpisodes else { return (try await series, nil) }
		let episodes = try await client.episodes(id).sorted {
			($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber)
		}
		return (try await series, episodes)
	}
}

extension View {
	// Keep the label's size so nearby controls stay put while the request runs.
	@ViewBuilder func actionProgress(_ busy: Bool, _ status: LocalizedStringKey) -> some View {
		if busy {
			hidden().overlay {
				ProgressView().controlSize(.small).accessibilityLabel(Text(status))
			}
		} else {
			self
		}
	}
}

struct Bookmark: View {
	let busy: Bool
	let monitored: Bool
	let subject: String
	var mixed = false
	let action: () -> Void
	var body: some View {
		Button(action: action) {
			Image(systemName: mixed ? "minus.circle.fill" : monitored ? "bookmark.fill" : "bookmark")
				.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
		}.buttonStyle(.borderless).disabled(busy)
			.accessibilityLabel((monitored ? "Unmonitor " : "Monitor ") + subject)
			.accessibilityValue(mixed ? "Partially monitored" : monitored ? "Monitored" : "Unmonitored")
			.actionProgress(busy, "Updating monitoring")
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
	private var busy: Bool { library.isMonitoring(show.id, .series(!show.monitored)) }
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
			Bookmark(busy: busy, monitored: show.monitored, subject: show.title, action: toggle)
				.background(.regularMaterial, in: Circle()).padding(4)
		}
		#if !os(tvOS)
			.simultaneousGesture(
				DragGesture(minimumDistance: 30).onEnded { value in
					let offset = value.translation
					guard offset.width > 84, abs(offset.height) < offset.width / 3, !busy else { return }
					toggle()
				})
		#endif
	}
}

struct MonitoringMenu: View {
	let show: Series
	let library: Library
	let apply: (MonitorChange) -> Void
	@State private var preset: MonitorPreset?
	var body: some View {
		Menu {
			Button(show.monitored ? "Unmonitor Series" : "Monitor Series") { apply(.series(!show.monitored)) }
				.disabled(library.isMonitoring(show.id, .series(!show.monitored)))
			Toggle(
				"Monitor New Seasons", isOn: Binding(get: { show.monitorNewItems != "none" }, set: { apply(.newSeasons($0)) }))
			Menu("Episode Presets") {
				ForEach(MonitorPreset.allCases, id: \.self) { option in Button(option.label) { preset = option } }
			}
		} label: {
			Label("Monitoring", systemImage: "bookmark")
		}
		.disabled(library.monitoringOptionsBusy(show.id))
		.actionProgress(library.monitoringOptionsBusy(show.id), "Updating monitoring")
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
