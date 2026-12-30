import CommonUI
import RadarrAPI
import SwiftUI

struct QueueActionSheet: View {
	@Environment(\.dismiss) private var dismiss
	@Bindable var review: QueueReview
	let name: String
	@State private var selection: Set<Int>
	@State private var grab: Bool
	@State private var removal = QueueAction.Removal()
	@State private var confirming = false
	@State private var operation: Task<Void, Never>?

	init(review: QueueReview, name: String) {
		self.review = review
		self.name = name
		let single = review.rows.count == 1 ? review.rows.first : nil
		_selection = State(initialValue: Set(single.map { [$0.id] } ?? []))
		_grab = State(initialValue: single?.supports(.grab) == true)
	}

	private var action: QueueAction { grab ? .grab : .remove(removal) }
	private var targets: [QueueItem] { review.rows.filter { selection.contains($0.id) && $0.supports(action) } }
	private var editing: Bool { review.results.isEmpty }

	var body: some View {
		NavigationStack {
			Form {
				Section { LabeledContent("Installation", value: name) }
				if review.busy {
					ProgressView("Checking queue…")
				} else if editing {
					choices
					entries
					preview
				} else {
					outcomes
				}
			}
			.navigationTitle(editing ? "Queue Actions" : "Queue Results")
			.toolbar {
				Button(editing ? "Cancel" : "Done") {
					review.cancel()
					dismiss()
				}.disabled(review.busy)
			}
			#if os(iOS)
				.panel(item: $review.problem) { errorCard($0) }
			#endif
		}
		.interactiveDismissDisabled(review.busy)
		.onDisappear { operation?.cancel() }
	}

	@ViewBuilder private var choices: some View {
		Section("Action") {
			if review.rows.contains(where: { $0.supports(.grab) }) {
				Picker("Action", selection: $grab) {
					Text("Grab now").tag(true)
					Text("Remove from queue").tag(false)
				}
			} else {
				Text("Remove from queue")
			}
			if !grab {
				if review.rows.contains(where: { $0.supports(.remove(.init(client: .delete))) }) {
					Picker("Download client", selection: $removal.client) {
						Text("Keep download").tag(QueueAction.Removal.Client.keep)
						if review.rows.contains(where: { $0.supports(.remove(.init(client: .category))) }) {
							Text("Change category").tag(QueueAction.Removal.Client.category)
						}
						Text("Remove download and data").tag(QueueAction.Removal.Client.delete)
					}
				}
				Picker("Blocklist", selection: $removal.block) {
					Text("Don’t block").tag(QueueAction.Removal.Block.none)
					Text("Block only").tag(QueueAction.Removal.Block.block)
					if review.rows.contains(where: { $0.supports(.remove(.init(block: .replace))) }) {
						Text("Block and search again").tag(QueueAction.Removal.Block.replace)
					}
				}
			}
		}
	}

	private var entries: some View {
		Section("Loaded entries") {
			ForEach(review.rows) { row in
				let eligible = row.supports(action)
				Button {
					if selection.remove(row.id) == nil { selection.insert(row.id) }
				} label: {
					Label {
						entry(row, detail: eligible ? row.stateLabel : "Unavailable for these choices — skipped")
					} icon: {
						Image(systemName: selection.contains(row.id) && eligible ? "checkmark.circle.fill" : "circle")
					}
				}
				.accessibilityValue(selection.contains(row.id) && eligible ? "Selected" : "Not selected")
				.disabled(!eligible)
			}
		}
	}

	private func entry(_ row: QueueItem, detail: String) -> some View {
		VStack(alignment: .leading) {
			Text(row.heading)
			if let title = row.title, title != row.heading { Text(title).font(.subheadline) }
			Text("#\(row.id) · \(detail)").font(.footnote).foregroundStyle(.secondary)
		}
	}

	private var preview: some View {
		let count = targets.count
		let verb = grab ? "Grab" : "Remove"
		return Section("Review") {
			Text("\(count) eligible · \(selection.count - count) skipped")
			if count > 0 { Text(consequences) }
			Button("\(verb) \(count)…", role: grab ? nil : .destructive) { confirming = true }
				.disabled(count == 0 || review.queue.loading)
				.confirmationDialog("\(verb) \(count) on \(name)?", isPresented: $confirming, titleVisibility: .visible) {
					Button("\(verb) \(count)", role: grab ? nil : .destructive) {
						operation = Task { [action, selection] in await review.confirm(action, selection: selection) }
					}
					Button("Cancel", role: .cancel) {}
				} message: { Text(consequences) }
		}
	}

	private var consequences: String {
		if grab { return "Ask Radarr to start downloading now, bypassing any delay. The client may still be unavailable." }
		var effects = ["Remove from the Radarr queue."]
		if targets.contains(where: { $0.pendingRelease }) {
			effects.append("Radarr may also clear other pending releases with the same movie title.")
		}
		switch removal.client {
		case .keep: effects.append("Leave client data alone. Tracked downloads may be ignored.")
		case .category: effects.append("Move downloads to the client’s post-import category.")
		case .delete: effects.append("Remove downloads from the client and delete their data. This can’t be undone.")
		}
		switch removal.block {
		case .none: effects.append("No blocklist or replacement search.")
		case .block: effects.append("Blocklist releases without requesting replacements.")
		case .replace: effects.append("Mark failed, blocklist and allow replacement downloads.")
		}
		return effects.joined(separator: " ")
	}

	@ViewBuilder private var outcomes: some View {
		#if !os(iOS)
			if let problem = review.problem { errorCard(problem) }
		#endif
		Section {
			Text(review.reply.rawValue).font(.headline)
			Text("Queue changes alone don’t confirm a download or other side effects. Check before repeating an action.")
			Button("Check queue again") { operation = Task { await review.recheck() } }
		}
		ForEach(review.rows) { row in
			if let result = review.results[row.id] { entry(row, detail: result.rawValue) }
		}
	}

	private func errorCard(_ problem: ConnectionForm.Model.Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: "Check queue again") {
			operation = Task { await review.recheck() }
		}
	}
}
