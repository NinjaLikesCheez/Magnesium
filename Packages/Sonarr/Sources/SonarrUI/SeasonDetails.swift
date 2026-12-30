import CommonUI
import SonarrAPI
import SwiftUI

struct SeasonDetails: View {
	let show: Series
	let scope: SeasonScope
	let library: Library
	let details: Details

	@Environment(\.scenePhase) private var phase
	@State private var retry = UUID()
	@State private var search: SearchTarget?
	@State private var selecting = false
	@State private var selection: Set<Int> = []

	private var current: Series { details.metadata ?? show }

	var body: some View {
		let seasons = SeasonGroup.groups(show: current, episodes: details.episodes ?? [], scope: scope)
		let populated = seasons.filter { !$0.episodes.isEmpty }
		List {
			if let issue = details.episodeProblem { ProblemView(problem: issue) { retry = UUID() } }
			if let issue = details.fileProblem { ProblemView(problem: issue) { retry = UUID() } }
			ForEach(populated) { group in
				Section {
					ForEach(group.episodes) { episode in
						episodeRow(episode)
					}
				} header: {
					if scope == .all { Text(group.scope.title) }
				}
			}
		}
		.overlay {
			if details.episodeProblem == nil, details.fileProblem == nil, populated.isEmpty {
				if details.episodes == nil {
					LoadingRows("Loading episodes", count: 3).padding(.horizontal).frame(maxHeight: .infinity, alignment: .top)
				} else {
					ContentUnavailableView("No episodes yet", systemImage: "tv")
				}
			}
		}
		.navigationTitle(scope.title)
		#if os(iOS)
			.navigationBarTitleDisplayMode(.inline)
			.navigationSubtitle(selecting ? "\(selection.count) selected" : current.title)
			.toolbar(.hidden, for: .tabBar)
			.listStyle(.insetGrouped)
			.contentMargins(.top, 12, for: .scrollContent)
		#endif
		.toolbar {
			ToolbarItemGroup(placement: .primaryAction) {
				if selecting {
					Button("Done") {
						selecting = false; selection.removeAll()
					}
				} else {
					Button("Select Episodes", systemImage: "checkmark.circle") { selecting = true }
						.disabled(populated.isEmpty)
					NavigationLink {
						HistoryView(library: library, scope: .series(show.id, scope.number))
					} label: {
						Label("History", systemImage: "clock.arrow.circlepath")
					}
				}
			}
		}
		.safeAreaBar(edge: .bottom) {
			if selecting {
				bulkBar
			} else if !populated.isEmpty {
				SeasonSearchBar(show: current, scope: scope, groups: populated, library: library, search: $search)
					#if os(iOS)
						.frame(maxWidth: .infinity)
						.background {
							let surface = Color(uiColor: .systemGroupedBackground)
							LinearGradient(colors: [.clear, surface.opacity(0.85), surface], startPoint: .top, endPoint: .bottom)
							.padding(.top, -24).ignoresSafeArea(edges: .bottom).allowsHitTesting(false)
						}
					#endif
			}
		}
		.onChange(of: populated.flatMap { $0.episodes.map(\.id) }) { _, ids in
			selection.formIntersection(ids)
			if ids.isEmpty { selecting = false }
		}
		.refreshable { await reload() }
		.task(id: phase == .active ? retry : nil) {
			guard phase == .active else { return }
			// A quick push can cancel the series screen's initial requests.
			let failed = details.episodeProblem != nil || details.fileProblem != nil
			if details.episodes == nil || details.files == nil || failed { await reload() }
		}
	}

	private func reload() async {
		async let episodes: Void = details.loadEpisodes(show.id, client: library.client)
		async let files: Void = details.loadFiles(show.id, client: library.client)
		_ = await (episodes, files)
	}

	private func update(_ change: MonitorChange) {
		let selected = selection
		Task {
			if await library.apply(change, to: show.id, details: details), !selected.isEmpty, selection == selected {
				selection.removeAll()
				selecting = false
			}
		}
	}

	private var bulkBar: some View {
		let searching = library.jobs.busy(.episodes(selection))
		let busy = library.isMonitoring(show.id, .episodes(selection, true))
		return HStack(spacing: 16) {
			Text("\(selection.count) selected").font(.subheadline)
			Spacer()
			Button("Search", systemImage: "magnifyingglass") {
				search = SearchTarget(command: .episodes(selection), label: "\(selection.count) episodes of \(current.title)")
			}
			.disabled(searching).actionProgress(searching, "Searching")
			.confirmSearch($search, library: library)
			bulkMonitor(true).disabled(busy)
			bulkMonitor(false).disabled(busy)
		}
		.labelStyle(.iconOnly).buttonStyle(.bordered).controlSize(.large)
		.disabled(selection.isEmpty).padding().sonarrBar()
	}

	private func bulkMonitor(_ value: Bool) -> some View {
		let pending =
			library.monitoring[show.id]?.contains {
				guard case .episodes(let ids, let target) = $0.change else { return false }
				return ids == selection && target == value
			} == true
		return Button(value ? "Monitor" : "Unmonitor", systemImage: value ? "bookmark.fill" : "bookmark.slash") {
			update(.episodes(selection, value))
		}.actionProgress(pending, "Updating monitoring")
	}

	@ViewBuilder private func episodeRow(_ episode: Episode) -> some View {
		let row = EpisodeRow(
			episode: episode, type: current.seriesType, quality: details.files?.file(for: episode)?.quality?.quality?.name)
		if selecting {
			let checked = selection.contains(episode.id)
			Button {
				if checked { selection.remove(episode.id) } else { selection.insert(episode.id) }
			} label: {
				HStack {
					Image(systemName: checked ? "checkmark.circle.fill" : "circle")
						.foregroundStyle(checked ? Color.accentColor : .secondary)
					row
				}
			}.buttonStyle(.plain).accessibilityAddTraits(checked ? .isSelected : [])
		} else {
			let busy = library.isMonitoring(show.id, .episodes([episode.id], !episode.monitored))
			let toggle = { update(.episodes([episode.id], !episode.monitored)) }
			HStack(spacing: 0) {
				NavigationLink {
					EpisodeDetails(
						episode: episode, type: current.seriesType, model: details, client: library.client, seriesID: show.id,
						library: library, seriesTitle: current.title)
				} label: {
					row
				}
				.navigationLinkIndicatorVisibility(.hidden)
				Bookmark(busy: busy, monitored: episode.monitored, subject: episode.title ?? "episode", action: toggle)
					.tint(episode.monitored ? Color.primary : .secondary)
			}
			#if os(iOS)
				.alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
			#endif
			.monitorSwipe(episode.monitored, enabled: !busy, action: toggle)
			.contextMenu {
				InteractiveButton(library: library, scope: .episode(show.id, episode.id))
				EpisodeSearchButton(jobs: library.jobs, id: episode.id)
			}
		}
	}
}

private struct SeasonSearchBar: View {
	let show: Series
	let scope: SeasonScope
	let groups: [SeasonGroup]
	let library: Library
	@Binding var search: SearchTarget?
	@Environment(\.dynamicTypeSize) private var size

	var body: some View {
		let busy = library.jobs.busy(.series(show.id, season: scope.number))
		let layout = size >= .xxLarge ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
		layout {
			Button {
				search = scope.search(show)
			} label: {
				Label("Automatic", systemImage: "magnifyingglass")
					.frame(maxWidth: .infinity)
			}
			.accessibilityLabel(busy ? "Searching" : "Automatic Search")
			.disabled(busy).actionProgress(busy, "Searching")
			.confirmSearch($search, library: library)

			if let number = scope.number {
				Button {
					library.releaseScope = .season(show.id, number)
				} label: {
					interactiveLabel
				}
			} else {
				Menu {
					ForEach(groups) { group in
						Button(group.scope.title) { library.releaseScope = .season(show.id, group.id) }
					}
				} label: {
					interactiveLabel
				}
			}
		}
		.labelStyle(.titleAndIcon)
		.font(.subheadline.weight(.semibold))
		.controlSize(.large)
		#if os(iOS)
			.buttonStyle(.glass)
		#else
			.buttonStyle(.bordered)
		#endif
		.frame(maxWidth: 480).padding(.horizontal, 18).padding(.vertical, 10)
	}

	private var interactiveLabel: some View {
		Label("Interactive", systemImage: "text.magnifyingglass")
			.frame(maxWidth: .infinity).accessibilityLabel("Interactive Search")
	}
}
