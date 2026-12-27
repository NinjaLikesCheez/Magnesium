//
//  TorrentListCoordinator.swift
//  Magnesium
//
//  Created by ninji on 10/05/2025.
//

import SwiftUI

struct TorrentNavigationView: View {
	@Environment(TorrentManager.self) var torrentManager
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass

	@Environment(TorrentListView.Model.self) private var model
	@State private var editMode: EditMode = .inactive

	var body: some View {
		let rows = torrentManager.filteredTorrents
		let targets = model.targets(in: rows)
		let compact = horizontalSizeClass == .compact
		Group {
			if compact {
				content(rows, targets: targets, compact: true)
			} else {
				NavigationSplitView {
					content(rows, targets: targets, compact: false)
				} detail: {
					detail(targets)
				}
				.navigationSplitViewStyle(.balanced)
			}
		}
		.onChange(of: rows.map(\.id)) { _, visible in
			// A filtered-out item must never be silently included in a batch action.
			model.selections.formIntersection(visible)
		}
		.onChange(of: editMode) { _, _ in model.selections.removeAll() }
		.onChange(of: compact) { _, isCompact in
			guard !editMode.isEditing else { return }
			model.resize(compact: isCompact, visible: rows)
		}
	}

	private func content(_ rows: [StandardTorrent], targets: [StandardTorrent], compact: Bool) -> some View {
		@Bindable var model = model
		return TorrentListView(
			selections: $model.selections,
			editMode: $editMode,
			rows: rows,
			targets: targets
		) { torrent in
			model.activate(torrent, compact: compact)
		}
		.searchToolbarBehavior(.minimize)
		.toolbar {
			selectToolbarItem
			if !editMode.isEditing {
				topBarTrailingSpacer
				addTorrentToolbarItem
				TorrentListStatusToolbar()
			}
			searchToolbarItem
		}
	}

	@ViewBuilder private func detail(_ targets: [StandardTorrent]) -> some View {
		if targets.count == 1, let torrent = targets.first {
			TorrentDetailView(torrent: torrent).id(ObjectIdentifier(torrent))
		} else {
			ContentUnavailableView(
				targets.isEmpty ? "No Selection" : "Multiple Selections",
				systemImage: "filemenu.and.selection",
				description: Text("Select a single torrent to see its details.")
			)
		}
	}

	/// Keeps Select and Add rendering as two distinct glass controls instead of merging into one pill.
	@ToolbarContentBuilder
	var topBarTrailingSpacer: some ToolbarContent {
		#if os(macOS)
			ToolbarSpacer(.fixed, placement: .primaryAction)
		#else
			ToolbarSpacer(.fixed, placement: .topBarTrailing)
		#endif
	}

	@ToolbarContentBuilder
	var addTorrentToolbarItem: some ToolbarContent {
		#if os(macOS)
			ToolbarItem(placement: .primaryAction) {
				AddTorrentButton()
			}
		#else
			ToolbarItem(placement: .topBarTrailing) {
				AddTorrentButton()
			}
		#endif
	}

	@ToolbarContentBuilder
	var selectToolbarItem: some ToolbarContent {
		#if os(macOS)
			ToolbarItem(placement: .primaryAction) {
				// EditButton()
				// ^ This doesn't work... because Apple are a small scale start up that can't possibly be expected to make working software
				Button(
					editMode.isEditing
						? String(localized: "action.done", bundle: .module) : String(localized: "action.select", bundle: .module)
				) {
					withAnimation {
						editMode = editMode.isEditing ? .inactive : .active
					}
				}
			}
		#else
			ToolbarItem(placement: .topBarTrailing) {
				// EditButton()
				// ^ This doesn't work... because Apple are a small scale start up that can't possibly be expected to make working software
				Button(
					editMode.isEditing
						? String(localized: "action.done", bundle: .module) : String(localized: "action.select", bundle: .module)
				) {
					withAnimation {
						editMode = editMode.isEditing ? .inactive : .active
					}
				}
			}
		#endif
	}

	/// Relocates the system search field to the bottom bar so it no longer collapses `selectToolbarItem`
	/// (the root cause of #69 was `.searchToolbarBehavior(.minimize)` while search lived in the top bar —
	/// in the bottom bar, minimize only collapses search itself, see `contentView`).
	/// Declared last in the bottom bar so the minimized search button sits at the trailing edge; the fixed
	/// spacer keeps it in its own glass container instead of merging with the preceding toolbar's pill.
	/// Unavailable on tvOS, so `.searchable` falls back to its default placement there.
	@ToolbarContentBuilder
	var searchToolbarItem: some ToolbarContent {
		#if !os(tvOS)
			ToolbarSpacer(.fixed, placement: .bottomBar)
			DefaultToolbarItem(kind: .search, placement: .bottomBar)
		#endif
	}
}
