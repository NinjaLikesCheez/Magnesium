import CommonArrUI
import RadarrAPI
import SwiftUI

struct ListExclusionEditor: View {
	@State private var model: ListAndMetadata.Model
	@State private var page: RadarrPage<ListExclusion>?
	@State private var selection: Set<Int> = []
	@State private var input = ""
	@State private var review: [ListExclusion] = []

	init(session: RadarrSession) { _model = State(initialValue: ListAndMetadata.Model(session: session)) }

	var body: some View {
		Form {
			ListServiceStatus(model: model) { await load(1) }
			if !model.pendingExclusions.isEmpty {
				Section("Unconfirmed exclusions") {
					Text(model.pendingExclusions.keys.sorted().map(String.init).joined(separator: ", ")).privacySensitive()
					let omitted = model.omittedExclusions
					if !omitted.isEmpty {
						Text("Omitted from Radarr’s reply: " + omitted.keys.sorted().map(String.init).joined(separator: ", "))
							.privacySensitive()
						Button("Recheck and Release Missing IDs") { Task { await model.resolveOmissions(omitted) } }
							.disabled(model.busy || model.session.adminWrite != nil)
						Text("Releases only IDs still absent from Radarr so you can review them again. Nothing is retried.")
					}
					Button("Check Without Resubmitting") { Task { await model.checkExclusions() } }
						.disabled(model.busy || model.session.adminWrite != nil)
				}
			}
			if !review.isEmpty {
				Section(removing ? "Allow These Movies Again?" : "Exclude These Movies?") {
					ForEach(review, id: \.tmdbId) { row in title(row) }
					Text("Exclusions prevent automatic list additions. They do not remove library movies.")
					Button(removing ? "Remove Exclusions" : "Add Exclusions", role: .destructive) { Task { await apply() } }
					Button("Cancel", role: .cancel) { review = [] }
				}.disabled(!model.ready)
			} else if let page {
				Section("Add by TMDB ID") {
					ProviderTextInput("Up to 25 IDs, separated by commas", text: $input)
					Button("Look Up and Review") {
						Task {
							if let rows = await model.run({ [input] in try await $0.resolveExclusions(input) }) { review = rows }
						}
					}.disabled(input.isEmpty)
				}.disabled(!model.ready)
				Section("\(page.totalRecords) exclusions · Page \(page.page)") {
					ForEach(page.records, id: \.tmdbId) { row in
						Toggle(isOn: Binding(get: { selection.contains(row.tmdbId) }, set: { selected in
							if selected { selection.insert(row.tmdbId) } else { selection.remove(row.tmdbId) }
						})) { title(row) }
					}
					Button("Review Removal (\(selection.count))") {
						review = page.records.filter { selection.contains($0.tmdbId) }
					}.disabled(selection.isEmpty)
					if page.page > 1 { Button("Previous Page") { Task { await load(page.page - 1) } } }
					if page.page * page.pageSize < page.totalRecords {
						Button("Next Page") { Task { await load(page.page + 1) } }
					}
				}.disabled(!model.ready)
			}
		}
		.navigationTitle("List Exclusions")
		.task { model.appear(); await load(1) }
		.onDisappear { model.leave() }
	}

	private var removing: Bool { review.first?.id != nil }

	private func title(_ row: ListExclusion) -> some View {
		Text("\(row.movieTitle) (\(String(row.movieYear))) · TMDB \(String(row.tmdbId))").privacySensitive()
	}

	private func load(_ number: Int) async {
		guard let result = await model.run({ try await $0.listExclusions(page: number) }) else { return }
		page = result
		selection = []
		review = []
	}

	private func apply() async {
		let rows = review
		guard let confirmed = await model.changeExclusions(rows, removing: removing) else { return }
		let missing = Set(rows.map(\.tmdbId)).subtracting(confirmed).sorted()
		input = ""
		review = []
		await load(1)
		model.message = missing.isEmpty ? "Confirmed \(confirmed.count) exclusion changes."
			: "Unconfirmed TMDB IDs: " + missing.map(String.init).joined(separator: ", ")
	}
}

extension ListAndMetadata.Model {
	var pendingExclusions: [Int: RadarrSession.MovieReservations.Attempt] {
		session.exclusions.attempts.filter { $0.value.phase == .uncertain }
	}

	var omittedExclusions: [Int: RadarrSession.MovieReservations.Attempt] {
		pendingExclusions.filter { $0.value.omitted }
	}

	func resolveOmissions(_ reviewed: [Int: RadarrSession.MovieReservations.Attempt]) async {
		let eligible = omittedExclusions.filter { reviewed[$0.key] === $0.value }
		guard !eligible.isEmpty, session.adminWrite == nil,
			let rows = await run({ try await $0.allExclusions() }),
			!Task.isCancelled, ready else { return }
		let present = Set(rows.map(\.tmdbId))
		var released: [Int] = []
		for (id, attempt) in eligible where session.exclusions.pending(id) === attempt {
			if present.contains(id) {
				session.exclusions.release(id, attempt: attempt, confirmation: .excluded)
			} else if !session.hasPendingAddition(id), !session.edits.isRemoving(tmdbID: id) {
				session.exclusions.releaseOmission(id, attempt: attempt)
				released.append(id)
			}
		}
		if !released.isEmpty { message = "Not excluded: " + released.sorted().map(String.init).joined(separator: ", ") }
	}

	func checkExclusions() async {
		let attempts = pendingExclusions
		guard !attempts.isEmpty, let ids = await run({ try await $0.excludedMovieIDs() }) else { return }
		for (id, attempt) in attempts where ids.contains(id) {
			session.exclusions.release(id, attempt: attempt, confirmation: .excluded)
		}
	}

	func changeExclusions(_ rows: [ListExclusion], removing: Bool) async -> Set<Int>? {
		guard ready, !rows.isEmpty else { return nil }
		let ids = Set(rows.map(\.tmdbId))
		guard ids.count == rows.count, ids.allSatisfy({
			session.exclusions[$0] == nil && !session.hasPendingAddition($0) && !session.edits.isRemoving(tmdbID: $0)
		}) else {
			problem = .changed
			return nil
		}
		let attempts = ids.map { ($0, session.exclusions.reserve($0)) }
		defer { for (id, attempt) in attempts { session.exclusions.release(id, attempt: attempt) } }
		let result: RadarrClient.ExclusionChangeResult? = await run(writing: true, reconcile: { result, uncertain in
			// Discover's pending reservations are positive claims: only presence can confirm an addition.
			guard !removing else { return }
			for (id, attempt) in attempts {
				if result?.confirmed?.contains(id) == true {
					session.exclusions.release(id, attempt: attempt, confirmation: .excluded)
				} else if uncertain || result != nil {
					session.exclusions.markUncertain(id, attempt: attempt, omitted: result?.omitted.contains(id) == true)
				}
			}
		}, { try await $0.exclusionChangeResult(rows, removing: removing) })
		if let result, result.confirmed == nil { problem = .uncertain }
		return result?.confirmed
	}
}
