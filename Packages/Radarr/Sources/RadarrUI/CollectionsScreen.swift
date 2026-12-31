import CommonUI
import RadarrAPI
import SwiftUI

struct CollectionsScreen: View {
	let session: RadarrSession
	let name: String
	@State private var selecting = false
	@State private var selected = Set<Int>()
	@State private var reviewing: Model.RefreshReview?

	var body: some View {
		let store = session.collections
		List {
			CollectionStatus(store: store)
			if store.bulkRefreshNotice {
				Section {
					Text("Policy confirmed. Radarr may still be adding movies in the background.")
					Button("Check for New Movies") {
						Task {
							await store.reload()
							if !store.stale { store.bulkRefreshNotice = false }
						}
					}
				}
			}
			if let snapshot = store.snapshot {
				refresh
				if snapshot.items.isEmpty {
					ContentUnavailableView("No collections", systemImage: "film.stack")
				} else {
					let items = snapshot.items.filter { selected.contains($0.tmdbId) }
					Section {
						Button(selecting ? "Cancel Selection" : "Select Collections") {
							selected.removeAll()
							selecting.toggle()
						}
						if selecting {
							NavigationLink("Edit Policy (\(items.count))") {
								CollectionEditor(session: session, name: name, items: items)
							}.disabled(items.isEmpty || !store.canChangeCollections)
						}
					}
					ForEach(snapshot.items) { item in
						if selecting {
							Button {
								if selected.remove(item.tmdbId) == nil { selected.insert(item.tmdbId) }
							} label: {
								HStack {
									Image(systemName: selected.contains(item.tmdbId) ? "checkmark.circle.fill" : "circle")
										.accessibilityHidden(true)
									label(item)
								}
							}.accessibilityValue(selected.contains(item.tmdbId) ? "Selected" : "Not selected")
						} else {
							NavigationLink { CollectionMembers(session: session, name: name, tmdb: item.tmdbId) } label: {
								label(item)
							}
						}
					}
				}
			}
		}
		.navigationTitle("Collections")
		.modifier(CollectionLoading(session: session))
	}

	private func label(_ item: MovieCollection) -> some View {
		VStack(alignment: .leading) {
			Text(item.label).font(.headline)
			Text(item.monitored.map { $0 ? "Monitored" : "Unmonitored" } ?? "Monitoring unknown")
			if let count = item.missingMovies { Text("Not added: \(count) · Excludes blocked movies") }
		}.font(.subheadline).accessibilityElement(children: .combine)
	}

	private var refresh: some View {
		let commands = session.commands
		let store = session.collections
		return Section {
			if let job = commands.jobs[.refreshCollections] {
				Text(job.refreshLabel)
				if job.state == .vanished || job.state == .unavailable {
					Button("Check Status") { Task { await commands.reconcile(job) } }
				}
				if job.canDismiss { Button("Dismiss Status") { commands.dismiss(job) } }
			} else if store.checkingRefresh {
				ProgressView("Checking collection changes…")
			} else if let approval = reviewing {
				CollectionEffects(name: name, snapshot: approval.snapshot, plan: nil)
				Button("Refresh All Collections") {
					reviewing = nil
					Task { await store.refresh(approval) }
				}.disabled(!session.collections.canChangeCollections)
				Button("Cancel", role: .cancel) { reviewing = nil }
			} else {
				Button("Review Collection Refresh", systemImage: "arrow.clockwise") {
					Task { reviewing = await store.reviewRefresh() }
				}.disabled(!store.canChangeCollections)
			}
		}
	}
}

private extension CommandJob {
	var refreshLabel: String {
		switch state {
		case .submitting: "Requesting collection refresh…"
		case .queued: "Collection refresh queued"
		case .running: "Refreshing collections…"
		case .completed: "Collection refresh completed"
		case .rejected: "Radarr rejected the refresh. Check your connection and server version."
		case .failed: "Collection refresh failed. Reload to check for changes."
		case .cancelled: "Collection refresh cancelled"
		case .cancelling: "Cancelling refresh…"
		case .unavailable: "Refresh status unavailable. Checking again…"
		case .vanished, .submissionUncertain, .cancellationUncertain:
			"Radarr may still refresh and add movies. Dismissing this status won’t stop it."
		}
	}
}

struct CollectionLoading: ViewModifier {
	let session: RadarrSession
	@Environment(\.scenePhase) private var phase

	func body(content: Content) -> some View {
		let store = session.collections
		content
			.modifier(CollectionErrors(store: store))
			.refreshable { await store.reload() }
			.radarrUpdates(session, .collections, busy: { store.liveRefreshBlocked }, refresh: { await store.reload() })
			.task(id: phase == .active ? session.commands.refreshID : nil) {
				if phase == .active { await store.reload() }
			}
	}
}

struct CollectionErrors: ViewModifier {
	@Bindable var store: CollectionsScreen.Model

	func body(content: Content) -> some View {
		content
			#if os(iOS)
				.panel(item: $store.problem) { problem in
					ErrorPanelCard(error: problem) { store.problem = nil }
				}
			#endif
	}
}

struct CollectionStatus: View {
	let store: CollectionsScreen.Model

	var body: some View {
		#if !os(iOS)
			if let problem = store.problem { ErrorPanelCard(error: problem) { store.problem = nil } }
		#endif
		if store.stale {
			if store.snapshot != nil { Text("Showing cached collections") }
			Button("Reload Collections") { Task { await store.reload() } }
		} else if store.snapshot == nil {
			ProgressView("Loading collections…")
		}
		if store.saving {
			ProgressView("Saving policy…")
		} else if store.pending != nil {
			Section {
				Text("Changes may still apply. Checking won’t repeat the edit. Dismissing won’t undo it.")
				Button("Check Policy") { Task { await store.reload() } }
				Button("Dismiss Unconfirmed Edit") { store.dismissPending() }
			}
		}
	}
}
