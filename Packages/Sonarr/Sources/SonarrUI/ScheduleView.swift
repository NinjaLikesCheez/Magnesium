import CommonArrUI
import CommonUI
import SonarrAPI
import SwiftUI
import SwiftUINavigation

struct ScheduleView: View {
	@Bindable var model: Schedule
	let library: Library
	@Environment(\.calendar) private var calendar
	@Environment(\.scenePhase) private var phase
	@State private var more: Date?
	@State private var retry = UUID()
	#if !os(tvOS)
		@State private var export = false
	#endif
	@State private var target: Destination?
	@State private var top = UUID()
	@State private var tagRetry = UUID()

	private struct Destination: Identifiable, Hashable {
		let id = UUID()
		let airing: Airing
		let series: Bool
		static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
		func hash(into hasher: inout Hasher) { hasher.combine(id) }
	}
	private struct Load: Equatable {
		let query: Schedule.Query
		let revision: UUID
		let page: Date?
		let retry: UUID
	}
	private var query: Schedule.Query { model.query(calendar) }

	var body: some View {
		let days = model.index.days(in: calendar)
		let request = Load(query: query, revision: library.monitoringRevision, page: more, retry: retry)
		List {
			Section {
				Picker("Calendar view", selection: $model.settings.mode) {
					ForEach(ScheduleMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
				}.pickerStyle(.segmented)
					.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
			}
			if model.settings.mode != .agenda {
				CalendarStrip(
					mode: model.settings.mode, selected: $model.selected, range: query.range, days: Set(days.keys),
					dayStatus: { $0 ? "Episodes scheduled" : "No episodes" }, move: { model.jump($0) }
				)
			}
			if let problem = model.problem {
				ProblemView(problem: problem) { retry = UUID() }
			}
			if model.end == nil && model.problem == nil {
				LoadingRows("Loading schedule", count: 3)
			} else if model.settings.mode == .agenda {
				agenda(days)
			} else {
				section(calendar.startOfDay(for: model.selected), rows: days[calendar.startOfDay(for: model.selected)] ?? [])
			}
		}
		.id(top)
		.onChange(of: model.settings.mode) { _, mode in
			more = nil
			if mode == .agenda { model.jump(.now) }
		}
		.onChange(of: phase, initial: true) { _, value in
			if value == .active { rollForward() }
		}
		.onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in rollForward() }
		.toolbar { tools }
		.refreshable { await model.load(query) }
		.task(id: phase == .active ? request : nil) {
			guard phase == .active else { return }
			let append = request.page != nil && request.page == model.end && model.settings.mode == .agenda
			await model.load(request.query, more: append)
		}
		.task(id: phase == .active ? tagRetry : nil) { if phase == .active { await model.loadTags() } }
		#if !os(tvOS)
			.sheet(isPresented: $export) { ScheduleExport(model: model) }
		#endif
		.navigationDestination(item: $target) { destination in
			if destination.series {
				SeriesDetails(show: destination.airing.series, library: library)
			} else {
				CalendarEpisode(airing: destination.airing, library: library)
			}
		}
	}

	private func rollForward() {
		if model.settings.mode == .agenda, !calendar.isDateInToday(model.anchor) {
			model.jump(.now)
			more = nil
			top = UUID()
		}
	}
	@ToolbarContentBuilder private var tools: some ToolbarContent {
		ToolbarItem {
			Button("Today") {
				model.jump(.now)
				top = UUID()
				more = nil
				retry = UUID()
			}
		}
		ToolbarItem {
			Menu {
				Toggle("Show Unmonitored", isOn: $model.settings.filter.unmonitored)
				Toggle("Premieres Only", isOn: $model.settings.filter.premieresOnly)
				TagPicker(tags: model.tags, selection: $model.settings.filter.tags, source: model.client)
				if model.tagsFailed { Button("Retry Loading Tags") { tagRetry = UUID() } }
				if model.settings.filter != ScheduleFilter() {
					Button("Clear Filters") { model.settings.filter = ScheduleFilter() }
				}
				#if !os(tvOS)
					Button("Export Calendar", systemImage: "square.and.arrow.up") { export = true }
				#endif
			} label: {
				Label(
					"Calendar options",
					systemImage: model.settings.filter == ScheduleFilter()
						? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
			}
		}
	}

	@ViewBuilder private func agenda(_ days: [Date: [ScheduledEpisode]]) -> some View {
		let start = query.range.lowerBound
		let dates = Set(days.keys).union([start]).sorted()
		ForEach(dates, id: \.self) { day in
			section(day, rows: days[day] ?? [])
		}
		if let end = model.end {
			Button {
				more = end
				retry = UUID()
			} label: {
				if model.busy {
					ProgressView("Loading more")
				} else {
					Text("Show more from \(end.formatted(date: .abbreviated, time: .omitted))")
				}
			}.disabled(model.busy)
				.id(end)
				.onAppear {
					guard let last = days.keys.max(), let boundary = calendar.date(byAdding: .day, value: -14, to: end)
					else { return }
					if last >= boundary, model.problem == nil, !model.busy {
						more = end
					}
				}
		}
	}

	private func section(_ day: Date, rows: [ScheduledEpisode]) -> some View {
		Section {
			if rows.isEmpty { Text("No scheduled episodes").foregroundStyle(.secondary) }
			ForEach(rows) { row in
				HStack {
					Button {
						target = Destination(airing: row.airing, series: false)
					} label: {
						AiringRow(item: row, library: library)
					}.buttonStyle(.plain)
					Menu {
						actions(row.airing)
					} label: {
						Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
					}.accessibilityLabel("Options for \(row.airing.series.title)").buttonStyle(.borderless)
				}.contextMenu { actions(row.airing) }
					.monitorSwipe(row.airing.episode.monitored, enabled: !busy(row.airing)) { toggle(row.airing) }
			}
		} header: {
			Text(calendar.isDateInToday(day) ? "Today" : day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
				.font(.headline).textCase(nil).foregroundStyle(calendar.isDateInToday(day) ? Color.red : Color.primary)
		}
	}
	private func busy(_ airing: Airing) -> Bool {
		library.isMonitoring(airing.series.id, .episodes([airing.id], !airing.episode.monitored))
	}
	private func toggle(_ airing: Airing) {
		Task { await library.apply(.episodes([airing.id], !airing.episode.monitored), to: airing.series.id) }
	}
	@ViewBuilder private func actions(_ airing: Airing) -> some View {
		InteractiveButton(library: library, scope: .episode(airing.series.id, airing.episode.id))
		EpisodeSearchButton(jobs: library.jobs, id: airing.episode.id)
		Button(airing.episode.monitored ? "Unmonitor" : "Monitor", systemImage: "bookmark") { toggle(airing) }.disabled(
			busy(airing))
		Button("Episode Details", systemImage: "play.rectangle") { target = Destination(airing: airing, series: false) }
		Button("View Series", systemImage: "tv") { target = Destination(airing: airing, series: true) }
	}
}

private struct CalendarEpisode: View {
	let airing: Airing
	let library: Library
	@State private var details = Details()
	var body: some View {
		EpisodeDetails(
			episode: airing.episode, type: airing.series.seriesType, model: details, client: library.client,
			seriesID: airing.series.id, library: library, seriesTitle: airing.series.title
		)
		.toolbar {
			NavigationLink {
				SeriesDetails(show: airing.series, library: library)
			} label: {
				Label("View Series", systemImage: "tv")
			}
		}
		.task { if airing.episode.hasFile { await details.loadEpisodes(airing.series.id, client: library.client) } }
	}
}

private struct AiringRow: View {
	let item: ScheduledEpisode
	let library: Library
	@Environment(\.dynamicTypeSize) private var size
	var body: some View {
		let show = item.airing.series
		let episode = item.airing.episode
		HStack(alignment: .top, spacing: 12) {
			if !size.isAccessibilitySize {
				Poster(id: show.id, library: library).frame(width: 54, height: 81)
			}
			VStack(alignment: .leading, spacing: 4) {
				if let time = episode.airtime {
					Text(time, style: .time).monospacedDigit().foregroundStyle(.secondary)
				} else {
					Text("Time unknown").foregroundStyle(.secondary)
				}
				Text(show.title).font(.headline)
				Text([episode.numbering(type: show.seriesType), episode.title].compactMap { $0 }.joined(separator: " · "))
				if item.airing.premiere {
					Label(episode.seasonNumber == 1 ? "Series premiere" : "Season premiere", systemImage: "star.fill").font(
						.caption.bold())
				}
				TimelineView(.periodic(from: .now, by: 60)) { context in
					if library.isMonitoring(show.id, .episodes([episode.id], !episode.monitored)) {
						ProgressView().controlSize(.small).accessibilityLabel("Updating monitoring")
					} else if !item.airing.monitored && !episode.hasFile {
						Label("Unmonitored", systemImage: "bookmark.slash").foregroundStyle(.secondary)
					} else if item.airing.onAir(at: context.date) {
						Label("On Air", systemImage: "antenna.radiowaves.left.and.right")
					} else {
						EpisodeStatus(episode: episode)
					}
				}
			}.font(.subheadline)
		}.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
			.contentShape(Rectangle()).accessibilityElement(children: .combine)
	}
}
