import Common
import SwiftUI

/// A single action bar above search and the keyboard, including while search is expanded.
struct TorrentListEditingActions: View {
	@Environment(TorrentManager.self) private var manager
	@Environment(TorrentListView.Model.self) private var model
	@Environment(\.dynamicTypeSize) private var textSize
	@Binding var editMode: EditMode
	@Binding var selections: Set<String>
	let targets: [StandardTorrent]

	@State private var removal: [StandardTorrent]?
	@State private var busy = false

	var body: some View {
		let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
		layout {
			Text(String(format: String(localized: "list.selected", bundle: .module), targets.count)).font(.subheadline)
				.monospacedDigit()
			Spacer(minLength: 0)
			HStack {
				Button {
					perform(.resume, targets)
				} label: {
					Label(String(localized: "action.resume", bundle: .module), systemImage: "play")
				}
				Button {
					perform(.pause, targets)
				} label: {
					Label(String(localized: "action.pause", bundle: .module), systemImage: "pause")
				}
				Button(role: .destructive) {
					removal = targets
				} label: {
					Label(String(localized: "action.remove", bundle: .module), systemImage: "trash")
				}
				.confirmationDialog(
					String(format: String(localized: "list.remove", bundle: .module), removal?.count ?? 0, manager.serverName),
					isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
					titleVisibility: .visible,
					presenting: removal
				) { rows in
					Button(String(localized: "list.keep-files", bundle: .module), role: .destructive) { perform(.delete, rows) }
					Button(String(localized: "list.delete-files", bundle: .module), role: .destructive) {
						perform(.deleteWithData, rows)
					}
				} message: { rows in
					Text(rows.prefix(3).map(\.name).joined(separator: "\n") + (rows.count > 3 ? "\n…" : ""))
				}
			}
			.labelStyle(.iconOnly)
			.buttonStyle(.glass)
			.controlSize(.large)
			.disabled(targets.isEmpty || busy)
		}
		.padding(.horizontal)
		.padding(.vertical, 6)
	}

	private enum Action { case pause, resume, delete, deleteWithData }

	private func perform(_ action: Action, _ rows: [StandardTorrent]) {
		guard !rows.isEmpty, !busy else { return }
		busy = true
		Task {
			defer { busy = false }
			do throws(TorrentClientError) {
				switch action {
				case .pause: try await manager.pause(rows)
				case .resume: try await manager.resume(rows)
				case .delete, .deleteWithData:
					try await manager.delete(rows, removeData: action == .deleteWithData)
					selections = []
					editMode = .inactive
				}
			} catch {
				if case let .removalFailed(ids) = error {
					selections = Set(ids).intersection(manager.torrents.keys)
					editMode = .active
				}
				let operation: ErrorReporting.Operation =
					switch action {
					case .resume: .resume
					case .pause: .pause
					case .delete: .delete
					case .deleteWithData: .deleteWithData
					}
				model.present(error, operation: operation)
			}
		}
	}
}
