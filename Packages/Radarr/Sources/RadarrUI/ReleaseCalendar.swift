import CommonArrUI
import CommonUI
import RadarrAPI
import SwiftUI

struct ReleaseCalendar: View {
	@Environment(\.radarrName) private var name
	@Environment(\.calendar) private var calendar
	@Environment(\.locale) private var locale
	private var labels: CalendarDayLabels { CalendarDayLabels(calendar: calendar, locale: locale) }
	@Environment(\.scenePhase) private var phase
	@State private var model: Model
	@State private var retry = UUID()
	@State private var tagRetry = UUID()
	@State private var page: Date?
	#if !os(tvOS)
		@State private var export: ReleaseExport.Snapshot?
	#endif
	private let now: () -> Date

	init(session: RadarrSession) {
		self.init(model: Model(session: session, now: .now), now: { .now })
	}

	init(model: Model, now: @escaping () -> Date) {
		self.now = now
		_model = State(initialValue: model)
	}

	private struct Request: Equatable {
		let query: Query
		let retry: UUID
		let page: Date?
	}

	var body: some View {
		let query = model.query(calendar)
		let rows = model.visible(query)
		let request = Request(query: query, retry: retry, page: page)
		ScrollViewReader { proxy in
			List {
				Picker("Calendar view", selection: $model.mode) {
					ForEach(CalendarMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
				}.pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets()).id("mode")
				content(query, rows: rows)
			}
			.toolbar {
				Button("Today") {
					model.selected = now()
					refresh()
					proxy.scrollTo("mode", anchor: .top)
				}
				options(query)
			}
		}
		.navigationTitle("Calendar")
		.onChange(of: model.mode) { _, mode in
			page = nil
			if mode == .agenda { model.selected = now() }
		}
		.onChange(of: phase, initial: true) { _, value in if value == .active { rollForward() } }
		.onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in rollForward() }
		.refreshable { await model.load(query) }
		.radarrUpdates(model.session, .calendar, busy: { model.busy }, refresh: {
			await model.load(model.query(calendar))
		})
		.task(id: phase == .active ? request : nil) {
			guard phase == .active else { return }
			await model.load(query, more: request.page != nil && request.page == model.end)
		}
		.task(id: phase == .active ? tagRetry : nil) { if phase == .active { await model.loadTags() } }
		.navigationDestination(item: $model.selectedMovie) { id in
			if let covers = model.session.covers {
				MovieDetail(id: id, session: model.session, covers: covers, name: name).id(id)
			}
		}
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
		#if !os(tvOS)
			.sheet(item: $export) { snapshot in
				ReleaseExport(snapshot: snapshot).environment(\.timeZone, snapshot.zone)
			}
			.onChange(of: model.failed) { _, failed in if failed { export = nil } }
		#endif
	}

	@ViewBuilder private func content(_ query: Query, rows: [ReleaseEvent]?) -> some View {
		let days = Dictionary(grouping: rows ?? [], by: \.day)
		if model.mode != .agenda {
			CalendarStrip(
				mode: model.mode, selected: $model.selected, range: query.range, days: Set(days.keys),
				dayStatus: { $0 ? "Releases scheduled" : "No releases" }, move: { model.selected = $0 }
			)
		}
		#if !os(iOS)
			if let problem = model.problem { errorCard(problem) }
		#endif
		if let rows {
			if model.failed {
				Button("Showing cached releases. Retry", systemImage: "exclamationmark.triangle") { retryLoad() }
			}
			if rows.isEmpty && model.filter != ReleaseFilter() {
				Button("No matching releases. Clear Filters") { model.filter = ReleaseFilter() }
			}
			if model.mode == .agenda {
				ForEach(Set(days.keys).union([query.range.lowerBound]).sorted(), id: \.self) { day in
					section(day, rows: days[day] ?? [])
				}
				if let end = model.end {
					Button {
						page = end
						retry = UUID()
					} label: {
						if model.busy {
							ProgressView("Loading releases")
						} else {
							Text("Show more from \(labels.abbreviated(end))")
						}
					}.disabled(model.busy)
				}
			} else {
				let day = calendar.startOfDay(for: model.selected)
				section(day, rows: days[day] ?? [])
			}
		} else if model.failed {
			ContentUnavailableView {
				Label("Calendar unavailable", systemImage: "calendar")
			} actions: {
				Button("Retry") { refresh() }
			}
		} else {
			LoadingRows("Loading releases", count: 3)
		}
	}

	private func section(_ day: Date, rows: [ReleaseEvent]) -> some View {
		Section {
			if rows.isEmpty { Text("No scheduled releases").foregroundStyle(.secondary) }
			ForEach(rows) { row in
				Button { model.open(row) } label: {
					HStack(spacing: 14) {
						Image(systemName: row.kind.icon).foregroundStyle(Color.accentColor).frame(width: 26)
						VStack(alignment: .leading, spacing: 4) {
							Text(row.movie.title ?? "Untitled Movie").font(.headline)
							Text(row.kind.label).font(.subheadline)
							if let monitored = row.movie.monitored {
								Text(monitored ? "Monitored" : "Unmonitored").font(.caption).foregroundStyle(.secondary)
							}
						}
						Spacer()
						Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
					}.contentShape(Rectangle()).accessibilityElement(children: .combine)
				}.buttonStyle(.plain).accessibilityHint("Open movie details")
			}
		} header: {
			Text(calendar.isDate(day, inSameDayAs: now()) ? "Today" : labels.section(day))
		}
	}

	private func options(_ query: Query) -> some View {
		Menu {
			Menu("Release Types") {
				ForEach(ReleaseEvent.Kind.allCases, id: \.self) { kind in
					Toggle(kind.label, isOn: membership(kind, in: $model.filter.kinds))
				}
			}
			Picker("Monitoring", selection: $model.filter.monitoring) {
				ForEach(ReleaseFilter.Monitoring.allCases, id: \.self) { Text($0.rawValue).tag($0) }
			}
			Menu("Tags (\(model.filter.tags.count))") {
				Button("All Tags") { model.filter.tags.removeAll() }
				ForEach(model.tags) { tag in
					Toggle(tag.label ?? "#\(tag.id)", isOn: membership(tag.id, in: $model.filter.tags))
				}
				if model.tagsFailed { Button("Retry Loading Tags") { tagRetry = UUID() } }
			}
			if model.filter != ReleaseFilter() { Button("Clear Filters") { model.filter = ReleaseFilter() } }
			#if !os(tvOS)
				Button("Export Calendar", systemImage: "square.and.arrow.up") {
					guard let rows = model.exportRows(query) else { return }
					export = ReleaseExport.Snapshot(rows: rows, zone: calendar.timeZone, now: now())
				}.disabled(model.exportRows(query) == nil)
			#endif
		} label: {
			Label("Calendar options", systemImage: model.filter == ReleaseFilter() ? "line.3.horizontal.decrease.circle"
				: "line.3.horizontal.decrease.circle.fill")
		}
	}

	private func membership<Value>(_ value: Value, in set: Binding<Set<Value>>) -> Binding<Bool> {
		Binding(
			get: { set.wrappedValue.contains(value) },
			set: { enabled in
				if enabled { set.wrappedValue.insert(value) } else { set.wrappedValue.remove(value) }
			})
	}

	private func errorCard(_ problem: ConnectionForm.Model.Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") {
			model.problem = nil
			retryLoad()
		}
	}

	private func retryLoad() {
		page = model.retryPage ? model.end : nil
		retry = UUID()
	}

	private func refresh() {
		page = nil
		retry = UUID()
	}

	private func rollForward() {
		if model.mode == .agenda, !calendar.isDate(model.selected, inSameDayAs: now()) {
			model.selected = now()
			page = nil
		}
	}
}

private extension ReleaseEvent.Kind {
	var icon: String {
		switch self {
		case .cinema: "film"
		case .digital: "tv"
		case .physical: "opticaldisc"
		}
	}
}
