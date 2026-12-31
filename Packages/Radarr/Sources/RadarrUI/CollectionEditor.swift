import CommonUI
import RadarrAPI
import SwiftUI

struct CollectionEditor: View {
	@Environment(\.dismiss) private var dismiss
	let session: RadarrSession
	let name: String
	@State private var items: [MovieCollection]
	@State private var changes: CollectionChanges
	@State private var options: CollectionOptions?
	@State private var problem: CollectionsScreen.Model.Problem?
	@State private var optionsFailed = false
	@State private var retry = UUID()
	@State private var review: CollectionsScreen.Model.Review?
	@State private var operation: Task<Void, Never>?

	init(session: RadarrSession, name: String, items: [MovieCollection]) {
		self.session = session
		self.name = name
		_items = State(initialValue: items)
		_changes = State(initialValue: items.count == 1 ? CollectionChanges(items[0]) : CollectionChanges())
	}

	private var bulk: Bool { items.count > 1 }
	private var plan: CollectionPlan { CollectionPlan(items: items, changes: changes) }

	var body: some View {
		let store = session.collections
		Form {
			CollectionStatus(store: store)
			Section("Editing on \(name)") {
				ForEach(items) { Text($0.label) }
			}
			if optionsFailed {
				#if !os(iOS)
					if let problem { ErrorPanelCard(error: problem) { self.problem = nil } }
				#endif
				Button("Retry Loading Options") { retry = UUID() }
			} else if let options, let snapshot = store.snapshot {
				Group {
					settings(options).disabled(review != nil)
					if let review {
						Section("Review Changes") {
							CollectionEffects(name: name, snapshot: review.snapshot, plan: review.plan)
							if let monitor = review.plan.changes.monitorMovies {
								let movies = review.existingMovies
								Text(monitor ? "Start monitoring: \(movies.count)" : "Stop monitoring: \(movies.count)").font(.headline)
								ForEach(movies, id: \.self) { Text($0) }
							}
							Button("Save Policy") { save(review, to: store) }
							Button("Keep Editing") { self.review = nil }
						}
					} else {
						if !options.permits(plan) && !bulk {
							Text("Choose a reachable folder, profile, availability and monitoring settings.")
						}
						let targets = plan.targets(in: snapshot)
						let known = snapshot.refreshScope(after: plan) != nil
						if !known { Text(CollectionsScreen.Model.Problem.refreshChanged.subtitle) }
						if !targets.complete { Text(CollectionsScreen.Model.Problem.incomplete.subtitle) }
						Button("Review Changes") { review = store.review(plan, in: snapshot, options: options) }
							.disabled(!known || !targets.complete || !options.permits(plan) || plan.matches(snapshot, targets: targets))
					}
				}.disabled(!store.canChangeCollections)
			} else {
				ProgressView("Loading options…")
			}
		}
		.navigationTitle("Collection Policy")
		.modifier(CollectionErrors(store: store))
		#if os(iOS)
			.panel(item: $problem) { error in ErrorPanelCard(error: error) { problem = nil } }
		#endif
		.task(id: retry) {
			problem = nil
			optionsFailed = false
			do {
				let loaded = try await store.loadOptions()
				if !Task.isCancelled { options = loaded }
			} catch {
				if !Task.isCancelled {
					optionsFailed = true
					problem = .init(error)
				}
			}
		}
		.onDisappear { operation?.cancel() }
	}

	private func save(_ approval: CollectionsScreen.Model.Review, to store: CollectionsScreen.Model) {
		guard operation == nil else { return }
		operation = Task {
			await store.save(approval)
			operation = nil
			guard !Task.isCancelled else { return }
			if store.problem == nil && (store.pending != nil || store.snapshot.map({
				approval.plan.matches($0, targets: approval.targets)
			}) == true) {
				dismiss()
			} else {
				review = nil
				if store.problem == .optionsChanged {
					options = nil
					retry = UUID()
				}
			}
		}
	}

	@ViewBuilder private func settings(_ options: CollectionOptions) -> some View {
		Section("Automatic Additions") {
			flag("Monitor Collections", $changes.monitored)
			flag("Search on Add", $changes.searchOnAdd)
			Picker("Minimum Availability", selection: $changes.minimumAvailability) {
				Text(bulk ? "Unchanged" : "Choose").tag(nil as MovieAvailability?)
				Text("Announced").tag(MovieAvailability.announced)
				Text("In Cinemas").tag(MovieAvailability.inCinemas)
				Text("Released").tag(MovieAvailability.released)
			}
			Picker("Root Folder", selection: $changes.rootFolderPath) {
				Text(bulk ? "Unchanged" : "Choose").tag(nil as String?)
				ForEach(options.roots) { Text($0.path).privacySensitive().tag($0.path) }
			}
			Picker("Quality Profile", selection: $changes.qualityProfileId) {
				Text(bulk ? "Unchanged" : "Choose").tag(nil as Int?)
				ForEach(options.profiles) { Text($0.value.name).tag($0.id) }
			}
		}
		if bulk {
			Section("Existing Movies") {
				flag("Monitor Movies", $changes.monitorMovies)
				Text("Tags can only be edited one collection at a time.").foregroundStyle(.secondary)
			}
		} else {
			Section("Tags") {
				if options.tags.isEmpty { Text("No tags configured") }
				ForEach(options.tags) { tag in
					Toggle(tag.value.label, isOn: Binding(get: { changes.tags?.contains(tag.id) == true }, set: { enabled in
						if enabled { changes.tags?.insert(tag.id) } else { changes.tags?.remove(tag.id) }
					}))
				}
			}
		}
	}

	private func flag(_ title: String, _ value: Binding<Bool?>) -> some View {
		Picker(title, selection: value) {
			Text(bulk ? "Unchanged" : "Choose").tag(nil as Bool?)
			Text("On").tag(true)
			Text("Off").tag(false)
		}
	}
}

struct CollectionEffects: View {
	let name: String
	let snapshot: CollectionSnapshot
	let plan: CollectionPlan?

	var body: some View {
		let candidates = snapshot.candidates(plan)
		Text("Radarr · \(name)").font(.headline)
		if plan?.items.count == 1 {
			Text("This changes future additions. Use Refresh All Collections to check for movies now.")
		} else {
			Text("Radarr will refresh all collections, including those outside your selection.")
			Text("Radarr may remove collections no longer on TMDB and their policies. It won’t delete movie files.")
		}
		Text("Monitored collections can add movies in cinemas or released. Existing files won’t move.")
		Text("Search on Add can start downloads.")
		Text("Possible additions: \(candidates.count)").font(.headline)
		ForEach(candidates) { movie in
			VStack(alignment: .leading) {
				Text("\(movie.title) · TMDB \(movie.id)")
				Text(movie.search.map { $0 ? "Add and search" : "Add only" } ?? "Search setting unknown")
					.font(.subheadline).foregroundStyle(.secondary)
			}.accessibilityElement(children: .combine)
		}
		Text("Based on known metadata. Exclusions and new information can change this list.").foregroundStyle(.secondary)
	}
}
