import SonarrAPI
import SwiftUI

struct QueueReview: Identifiable {
	let id = UUID()
	let selected: [QueueEntry]
	let removing: Bool
	var targets: [QueueEntry] { removing ? selected : selected.filter(\.pending) }
	func affected(in snapshot: [QueueEntry]) throws -> [QueueEntry] {
		guard !targets.isEmpty, targets.allSatisfy({ item in snapshot.contains { item.sameRelease($0) } }) else {
			throw Failure.path
		}
		let ids = Set(targets.map(\.id))
		let downloads = Set(targets.filter { !$0.pending }.compactMap(\.downloadId).filter { !$0.isEmpty })
		return snapshot.filter { ids.contains($0.id) || (!$0.pending && downloads.contains($0.downloadId ?? "")) }
	}
	func validate(_ previous: [QueueEntry], against snapshot: [QueueEntry]) throws {
		let fresh = try affected(in: snapshot)
		guard previous.count == fresh.count, previous.allSatisfy({ item in fresh.contains { item.sameRelease($0) } }) else {
			throw Failure.path
		}
	}
}

struct QueueReviewSheet: View {
	let library: Library
	let review: QueueReview
	@Environment(\.dismiss) private var dismiss
	@State private var choices = QueueChange()
	@State private var affected: [QueueEntry] = []
	@State private var busy = false
	@State private var confirm = false
	@State private var message: String?
	private var pendingOnly: Bool { affected.allSatisfy(\.pending) }
	private var title: String { review.removing ? "Remove from Queue" : "Grab Now" }
	private var valid: Bool {
		!affected.isEmpty && !busy && message == nil && (!review.removing || choices.valid(affected))
	}
	var body: some View {
		NavigationStack {
			Form {
				if let message {
					Text(message)
				} else if affected.isEmpty {
					ProgressView("Checking affected downloads")
				} else {
					Section("Affected items") {
						ForEach(affected) { row in
							ActivityRow(id: row.artworkID, library: library, title: row.heading, subtitle: row.context) {
								Text(row.title ?? row.state).foregroundStyle(.secondary)
							}
						}
					}
					if !review.removing {
						let unavailable = review.selected.filter { !$0.pending }
						if !unavailable.isEmpty {
							Section("Not pending · skipped") { ForEach(unavailable) { Text($0.title ?? $0.heading) } }
						}
						Text("Send the pending releases to the download client now, without waiting for the delay.")
					} else {
						options
					}
				}
			}
			.disabled(busy)
			.navigationTitle(title)
			.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) } }
			.safeAreaInset(edge: .bottom) {
				if message == nil {
					Button(role: review.removing ? .destructive : nil) {
						confirm = true
					} label: {
						Text(busy ? "Updating…" : title).frame(maxWidth: .infinity)
					}.buttonStyle(.borderedProminent).controlSize(.large).disabled(!valid).padding().background(.bar)
				}
			}
			.confirmationDialog("\(title) on \(library.serverName)?", isPresented: $confirm, titleVisibility: .visible) {
				Button(title, role: review.removing ? .destructive : nil) {
					guard valid else { return }
					busy = true
					Task { await submit() }
				}
				Button("Cancel", role: .cancel) {}
			} message: {
				Text(summary)
			}
			.task {
				do { affected = try review.affected(in: await library.client.queueSnapshot()) } catch {
					message = "Could not verify the current queue. Close and refresh before trying again."
				}
			}
		}.interactiveDismissDisabled(busy)
	}
	private var summary: String {
		guard review.removing else { return "Start \(review.targets.count) pending releases now?" }
		var description = pendingOnly ? "Cancel the pending releases." : removalText
		if choices.block != .none { description += " Blocklist these releases." }
		if choices.block == .replace { description += " Sonarr may start replacement downloads." }
		return description + " Affects \(affected.count) queue entries."
	}
	private var removalText: String {
		switch choices.method {
		case .remove: "Remove the downloads from the client. Downloaded files may be deleted."
		case .ignore:
			choices.valid(affected)
				? "Stop tracking in Sonarr and leave the downloads in the client."
				: "Unmatched downloads cannot be ignored. Choose a client action."
		case .category: "Move the downloads to the post-import category in the client."
		}
	}
	@ViewBuilder private var options: some View {
		if !pendingOnly {
			Section {
				Picker("Client Action", selection: $choices.method) {
					Text(affected.allSatisfy({ $0.pending || $0.seriesId != nil }) ? "Leave in Client" : "Choose Action").tag(
						QueueChange.Removal.ignore)
					Text("Remove from Client").tag(QueueChange.Removal.remove)
					if affected.allSatisfy({ !$0.pending && $0.downloadClientHasPostImportCategory == true }) {
						Text("Change Category").tag(QueueChange.Removal.category)
					}
				}
			} footer: {
				Text(removalText)
			}
		}
		Section {
			Picker("Blocklist", selection: $choices.block) {
				Text("Do Not Blocklist").tag(QueueChange.Block.none)
				Text("Blocklist Only").tag(QueueChange.Block.only)
				if !affected.contains(where: { $0.pending }) {
					Text("Blocklist and Search").tag(QueueChange.Block.replace)
				}
			}
		} footer: {
			Text(
				"Blocklisting prevents Sonarr from grabbing this release again. Only Blocklist and Search requests a replacement."
			)
		}
	}
	private func submit() async {
		defer { busy = false; library.activityRevision = UUID() }
		do {
			let fresh = try await library.client.queueSnapshot()
			try review.validate(affected, against: fresh)
			let current = try review.affected(in: fresh)
			guard !review.removing || choices.valid(current) else { throw Failure.path }
			try await library.client.applyQueue(review.targets, removal: review.removing ? choices : nil)
			dismiss()
		} catch {
			if let snapshot = try? await library.client.queueSnapshot() {
				let remaining = review.targets.filter { item in snapshot.contains { item.sameRelease($0) } }.count
				message =
					"Not confirmed. \(remaining) of \(review.targets.count) still match. Check Queue before retrying."
			} else {
				message = "Outcome unknown. Refresh Queue before taking another action."
			}
		}
	}
}
