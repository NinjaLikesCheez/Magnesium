import Common
import Foundation
import Observation
import RadarrAPI
import SwiftUINavigation

struct CollectionOptions: Sendable {
	let roots: [RootFolder]
	let profiles: [CollectionOption<MovieAddChoices.Profile>]
	let tags: [CollectionOption<MovieAddChoices.Tag>]

	struct Inherited: Equatable, Sendable {
		let rootIDs: [Data: Int]
		let profiles: [Int: CollectionOption<MovieAddChoices.Profile>]
		let tags: [Int: CollectionOption<MovieAddChoices.Tag>]
	}

	func inherited(_ scope: CollectionSnapshot.RefreshScope) -> Inherited? {
		var rootIDs: [Data: Int] = [:]
		for root in roots {
			let path = Data(root.path.utf8)
			guard scope.rootPaths.contains(path) else { continue }
			guard rootIDs.updateValue(root.id, forKey: path) == nil else { return nil }
		}
		guard rootIDs.count == scope.rootPaths.count else { return nil }
		let selectedProfiles = profiles.filter { scope.profiles.contains($0.id) }
		let selectedTags = tags.filter { scope.tags.contains($0.id) }
		guard selectedProfiles.count == scope.profiles.count, selectedTags.count == scope.tags.count else { return nil }
		return Inherited(rootIDs: rootIDs,
			profiles: Dictionary(uniqueKeysWithValues: selectedProfiles.map { ($0.id, $0) }),
			tags: Dictionary(uniqueKeysWithValues: selectedTags.map { ($0.id, $0) }))
	}

	static func read(_ client: RadarrClient) async throws -> Self {
		async let roots = client.rootFolders()
		async let profiles = client.collectionProfiles()
		async let tags = client.collectionTags()
		return try await Self(roots: roots.filter(\.accessible), profiles: profiles, tags: tags)
	}

	func matches(_ reviewed: Self, for plan: CollectionPlan) -> Bool {
		guard permits(plan) else { return false }
		let changes = plan.changes
		if let path = changes.rootFolderPath {
			let root = roots.first { $0.path.utf8.elementsEqual(path.utf8) }
			guard root?.id == reviewed.roots.first(where: { $0.path.utf8.elementsEqual(path.utf8) })?.id else { return false }
		}
		if let id = changes.qualityProfileId,
			profiles.first(where: { $0.id == id }) != reviewed.profiles.first(where: { $0.id == id }) { return false }
		if let selected = changes.tags {
			let affected = selected.union(plan.items.first?.tags ?? [])
			for id in affected {
				guard let tag = tags.first(where: { $0.id == id }),
					tag == reviewed.tags.first(where: { $0.id == id }) else { return false }
			}
		}
		return true
	}

	func permits(_ plan: CollectionPlan) -> Bool {
		let changes = plan.changes
		if let path = changes.rootFolderPath, !roots.contains(where: { $0.path.utf8.elementsEqual(path.utf8) }) {
			return false
		}
		if let profile = changes.qualityProfileId, !profiles.contains(where: { $0.id == profile }) { return false }
		if let selected = changes.tags, !selected.isSubset(of: tags.map(\.id)) { return false }
		if plan.items.count == 1 {
			return changes.monitored != nil && changes.searchOnAdd != nil && changes.minimumAvailability != nil
				&& changes.qualityProfileId != nil && changes.rootFolderPath != nil && changes.tags != nil
		}
		return !plan.items.isEmpty && changes != CollectionChanges()
	}
}

extension CollectionsScreen {
	@MainActor @Observable final class Model {
		private weak var session: RadarrSession?
		private(set) var snapshot: CollectionSnapshot?
		private(set) var pending: CollectionPlan?
		private var targets = CollectionPlan.Targets()
		private(set) var saving = false
		private(set) var checkingRefresh = false
		private var refreshReviewID: UUID?
		private var refreshAuthorized = false
		var bulkRefreshNotice = false
		private(set) var stale = false
		private var read: UUID?
		var liveRefreshBlocked: Bool { saving || checkingRefresh || read != nil }
		var problem: Problem?

		init(session: RadarrSession) { self.session = session }

		func invalidate() {
			finishEdit()
			session = nil
			read = nil
			snapshot = nil
		}

		func reload() async {
			guard let session, !saving, !checkingRefresh, !Task.isCancelled else { return }
			let token = UUID()
			read = token
			defer { if read == token { read = nil } }
			do {
				let value = try await session.withClient { try await CollectionSnapshot.read($0) }
				guard read == token, !Task.isCancelled else { return }
				if snapshot?.items != value.items || value.refreshScope() == nil { refreshReviewID = nil }
				snapshot = value
				stale = false
				problem = nil
				if let pending, pending.matches(value, targets: targets) {
					bulkRefreshNotice = pending.items.count > 1
					finishEdit()
				}
			} catch {
				guard read == token, !Task.isCancelled else { return }
				stale = true
				refreshReviewID = nil
				problem = Problem(error)
			}
		}

		func dismissPending() { if !saving { finishEdit() } }

		private func finishEdit() {
			session?.edits.releaseCollectionMovies(Set(targets.movieIDs.values))
			targets = .init()
			pending = nil
		}

		// Reserve either operation on the main actor before its first suspension.
		var canChangeCollections: Bool {
			guard let session, !saving, !checkingRefresh, pending == nil, !stale else { return false }
			guard let refresh = session.commands.jobs[.refreshCollections] else { return true }
			return !refresh.reservesMovies
		}

		struct Review: Sendable {
			let plan: CollectionPlan
			let options: CollectionOptions
			let inherited: CollectionOptions.Inherited?
			let snapshot: CollectionSnapshot
			let targets: CollectionPlan.Targets
			var existingMovies: [String] {
				var remaining = targets.movieIDs
				return plan.items.flatMap { item in
					snapshot.rows(item).compactMap { row -> String? in
						guard let id = remaining.removeValue(forKey: row.id) else { return nil }
						return "\(row.title) · TMDB \(row.id) · Radarr \(id)"
					}
				}
			}
			let generation: UUID?
			let activity: RadarrSession.CollectionActivity?
		}

		func loadOptions() async throws -> CollectionOptions {
			guard let session else { throw CancellationError() }
			return try await session.withClient { try await CollectionOptions.read($0) }
		}

		func review(_ plan: CollectionPlan, in snapshot: CollectionSnapshot, options: CollectionOptions) -> Review {
			let inherited = snapshot.refreshScope(after: plan).flatMap { options.inherited($0) }
			return Review(plan: plan, options: options, inherited: inherited, snapshot: snapshot,
				targets: plan.targets(in: snapshot), generation: session?.generation, activity: session?.collectionActivity)
		}

		func save(_ review: Review) async {
			guard canChangeCollections else { return }
			await submit(review)
			if pending != nil { await reload() }
		}

		private func submit(_ review: Review) async {
			guard let session, !Task.isCancelled, let snapshot else { return }
			let plan = review.plan
			let reviewed = review.targets
			guard reviewed.complete else { problem = .incomplete; return }
			guard review.snapshot.refreshScope(after: plan) != nil, snapshot.refreshScope(after: plan) != nil
			else { problem = .refreshChanged; return }
			guard review.generation == session.generation, let activity = review.activity,
				activity == session.collectionActivity, plan.targets(in: snapshot) == reviewed,
				plan.items.allSatisfy({ snapshot.collection($0.tmdbId) == $0 })
			else { problem = .changed; return }
			guard !plan.matches(snapshot, targets: reviewed) else { return }
			guard session.edits.reserveCollectionMovies(Set(reviewed.movieIDs.values)) else {
				problem = .busy
				return
			}
			targets = reviewed
			refreshReviewID = nil
			read = nil
			saving = true
			problem = nil
			defer {
				saving = false
				if pending == nil { finishEdit() }
			}
			do {
				let (current, options) = try await session.withClient { client in
					async let current = CollectionSnapshot.read(client)
					async let options = CollectionOptions.read(client)
					return try await (current, options)
				}
				guard self.session != nil, !Task.isCancelled else { return }
				guard activity == session.collectionActivity else { problem = .changed; return }
				self.snapshot = current
				guard let scope = current.refreshScope(after: plan),
					plan.items.count == 1 || current.items == review.snapshot.items
				else { problem = .refreshChanged; return }
				guard options.matches(review.options, for: plan), let inherited = options.inherited(scope),
					inherited == review.inherited else { problem = .optionsChanged; return }
				guard plan.items.allSatisfy({ current.collection($0.tmdbId) == $0 }),
					plan.targets(in: current) == reviewed, current.candidates(plan) == review.snapshot.candidates(plan)
				else { problem = .changed; return }
				pending = plan
				try await session.withMutation(
					isCurrent: { session.collectionActivity == activity },
					{ try await $0.updateCollections(plan.items, changes: plan.changes) }
				)
			} catch {
				guard self.session != nil else { return }
				if !(error is RadarrWriteError) {
					pending = nil
					if !Task.isCancelled {
						problem = activity == session.collectionActivity ? Problem(error) : .changed
					}
					return
				}
			}
		}
	}
}

extension CollectionsScreen.Model {
	struct RefreshReview {
		fileprivate let id = UUID()
		let activity: RadarrSession.CollectionActivity
		let snapshot: CollectionSnapshot
		let inherited: CollectionOptions.Inherited
	}

	func reviewRefresh() async -> RefreshReview? {
		guard canChangeCollections, let snapshot, let activity = session?.collectionActivity,
			!Task.isCancelled else { return nil }
		refreshReviewID = nil
		guard let scope = snapshot.refreshScope() else { problem = .refreshChanged; return nil }
		checkingRefresh = true
		read = nil
		defer { checkingRefresh = false }
		do {
			let options = try await loadOptions()
			guard session != nil, !Task.isCancelled else { return nil }
			guard activity == session?.collectionActivity, let inherited = options.inherited(scope)
			else { problem = .refreshChanged; return nil }
			let review = RefreshReview(activity: activity, snapshot: snapshot, inherited: inherited)
			refreshReviewID = review.id
			problem = nil
			return review
		} catch {
			if session != nil, !Task.isCancelled { problem = Problem(error) }
			return nil
		}
	}

	func refresh(_ review: RefreshReview) async {
		guard let session, canChangeCollections, !Task.isCancelled else { return }
		guard review.id == refreshReviewID else { problem = .refreshChanged; return }
		refreshReviewID = nil
		guard review.activity == session.collectionActivity else { problem = .refreshChanged; return }
		checkingRefresh = true
		read = nil
		defer {
			checkingRefresh = false
			refreshAuthorized = false
		}
		do {
			let (current, options) = try await session.withClient { client in
				async let current = CollectionSnapshot.read(client)
				async let options = CollectionOptions.read(client)
				return try await (current, options)
			}
			guard self.session != nil, !Task.isCancelled else { return }
			guard review.activity == session.collectionActivity else { problem = .refreshChanged; return }
			snapshot = current
			guard let scope = current.refreshScope(), options.inherited(scope) == review.inherited,
				current.items == review.snapshot.items,
				current.candidates() == review.snapshot.candidates() else { problem = .refreshChanged; return }
			refreshAuthorized = true
			await session.commands.submit(.refreshCollections)
			if self.session != nil, review.activity != session.collectionActivity,
				session.commands.jobs[.refreshCollections] == nil { problem = .refreshChanged }
		} catch {
			guard self.session != nil, !Task.isCancelled else { return }
			stale = true
			problem = Problem(error)
		}
	}

	// CommandJobs consumes this on the main actor before its first suspension.
	func consumeRefreshAuthorization() -> Bool {
		defer { refreshAuthorized = false }
		return refreshAuthorized
	}
}

extension CollectionsScreen.Model {
	@CasePathable enum Problem: VisualError, Identifiable {
		case refreshChanged, optionsChanged
		case changed, unavailable, unsupported, rejected, metadata, busy, incomplete
		var id: Self { self }
		var title: String { "Radarr Collections" }
		var systemName: String { "exclamationmark.triangle" }
		var subtitle: String {
			switch self {
			case .refreshChanged: "Refresh details changed or are incomplete. Reload collections and review again."
			case .optionsChanged: "Collection options changed. Your draft is still here. Review the updated choices."
			case .incomplete: "Reload collections to verify existing movies, or leave movie monitoring unchanged."
			case .busy: "A movie edit is still pending. Check its status before saving the collection policy."
			case .changed: "Collections or options changed. Reopen the policy and review the new values."
			case .unavailable: "Couldn’t load data. Check your connection and try again."
			case .unsupported: "Collections aren’t available on this server."
			case .rejected: "Radarr rejected these settings. Check the folder and quality profile."
			case .metadata: "Radarr couldn’t find this movie. Refresh the collection and try again."
			}
		}

		init(_ error: any Error) {
			switch error as? RadarrError {
			case .http(404), .http(405): self = .unsupported
			case .validation: self = .rejected
			default: self = .unavailable
			}
		}
	}
}
