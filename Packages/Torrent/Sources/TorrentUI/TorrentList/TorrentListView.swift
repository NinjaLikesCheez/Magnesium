import Common
import MagnesiumModule
import SwiftUI
import SwiftUINavigation

public struct TorrentListView: View {
	@Environment(Model.self) private var model
	@Environment(TorrentManager.self) private var manager
	@Environment(TorrentPreferences.self) private var preferences
	@Binding var selections: Set<String>
	@Binding var editMode: EditMode
	let rows: [StandardTorrent]
	let targets: [StandardTorrent]
	let activate: (StandardTorrent) -> Void

	public var body: some View {
		@Bindable var manager = manager
		List(selection: editMode.isEditing ? $selections : nil) {
			if rows.isEmpty && manager.lastSuccess == nil && (manager.refreshError == nil || manager.isRefreshing) {
				LoadingRows(Text("list.loading", bundle: .module), layout: .transfer, count: 5)
			}
			ForEach(rows) { torrent in
				if editMode.isEditing {
					TorrentListRow(torrent: .init(torrent: torrent)).tag(torrent.id)
				} else {
					Button {
						activate(torrent)
					} label: {
						TorrentListRow(torrent: .init(torrent: torrent))
					}
					.buttonStyle(.plain)
					.listRowBackground(selections.contains(torrent.id) ? Color.accentColor.opacity(0.14) : nil)
				}
			}
		}
		.environment(\.editMode, $editMode)
		.refreshable { await refresh() }
		.searchable(text: $manager.searchQuery)
		.navigationTitle(manager.serverName)
		.overlay { if rows.isEmpty { emptyState } }
		.safeAreaInset(edge: .top) {
			if let date = manager.lastSuccess, manager.refreshError != nil {
				Button {
					Task { await refresh() }
				} label: {
					Label(
						"Last updated \(date.formatted(date: .omitted, time: .standard)) · Retry",
						systemImage: "exclamationmark.triangle"
					)
					.font(.subheadline)
					.frame(maxWidth: .infinity)
					.padding(8)
					.background(.regularMaterial)
				}
				.disabled(manager.isRefreshing)
			}
		}
		.safeAreaBar(edge: .bottom) {
			if editMode.isEditing {
				TorrentListEditingActions(editMode: $editMode, selections: $selections, targets: targets)
			}
		}
	}

	@ViewBuilder private var emptyState: some View {
		if manager.lastSuccess == nil {
			if let error = manager.refreshError, !manager.isRefreshing {
				ContentUnavailableView {
					Label(error.title, systemImage: error.systemName)
				} description: {
					Text(error.subtitle)
				} actions: {
					Button(String(localized: "action.retry", bundle: .module)) { Task { await refresh() } }
				}
			}
		} else if !manager.searchQuery.isEmpty || preferences.filterOptions != .init() {
			ContentUnavailableView {
				Label(String(localized: "list.no-matches", bundle: .module), systemImage: "line.3.horizontal.decrease.circle")
			} actions: {
				Button(String(localized: "action.clear-filters", bundle: .module)) {
					manager.searchQuery = ""
					preferences.filterOptions = .init()
				}
			}
		} else {
			ContentUnavailableView {
				Label(String(localized: "list.empty", bundle: .module), systemImage: "tray")
			} actions: {
				AddTorrentButton().labelStyle(.titleAndIcon)
			}
		}
	}

	private func refresh() async {
		do { try await manager.refresh() } catch { model.present(error, operation: .refresh) }
	}
}

extension TorrentListView {
	@Observable
	public final class Model {
		public var error: Error?
		public var destination: Destination?

		var selections: Set<String> = []

		public init() {}

		func targets(in rows: [StandardTorrent]) -> [StandardTorrent] {
			guard !selections.isEmpty else { return [] }
			return rows.filter { selections.contains($0.id) }
		}

		func activate(_ row: StandardTorrent, compact: Bool) {
			selections = compact ? [] : [row.id]
			destination = compact ? .detail(row) : nil
		}

		func resize(compact: Bool, visible: [StandardTorrent]) {
			if compact {
				let rows = targets(in: visible)
				selections.removeAll()
				if rows.count == 1, let row = rows.first { destination = .detail(row) }
			} else if case let .detail(row) = destination {
				selections = visible.contains(where: { $0 === row }) ? [row.id] : []
				destination = nil
			}
		}

		/// Records a client failure for Sentry, then presents it in the error panel.
		public func present(_ error: TorrentClientError, operation: ErrorReporting.Operation) {
			ErrorReporting.capture(error, feature: .client, operation: operation)
			self.error = .clientError(ClientFailure(error))
		}

		/// Records a file-import failure for Sentry, then presents it in the error panel.
		public func presentFileImport(_ message: String) {
			let error = FileImportError(message)
			ErrorReporting.capture(error, feature: .fileImport, operation: .import)
			self.error = .fileImportError(error)
		}

		/// Stack-navigation targets for the TorrentList feature.
		@CasePathable
		public enum Destination: Hashable {
			/// Navigate to the detailed view of a specific torrent
			case detail(StandardTorrent)
		}

		/// Modal error presentations for the TorrentList feature.
		@CasePathable
		public enum Error: Hashable, Identifiable {
			public var id: Self { self }

			case clientError(ClientFailure)
			case fileImportError(FileImportError)  // fileImport API throws any Error... so manually build it
		}

		/// A file-import failure message. `id` is the message itself since these carry no other identity.
		public struct FileImportError: VisualError, Identifiable {
			public var title: String { "File Import Error" }
			public var systemName: String { "square.and.arrow.down.badge.xmark" }
			public var subtitle: String { message }
			public var id: String { message }
			public let message: String

			public init(_ message: String) {
				self.message = message
			}
		}
	}
}
