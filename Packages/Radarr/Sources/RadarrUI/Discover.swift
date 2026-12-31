import CommonArrUI
import CommonUI
import RadarrAPI
import SwiftUI

struct Discover: View {
	@Environment(\.scenePhase) private var phase
	@State private var model: Model
	@State private var retry = UUID()
	@State private var check: Task<Void, Never>?
	@Environment(\.dynamicTypeSize) private var size
	let name: String

	init(session: RadarrSession, name: String) {
		_model = State(initialValue: Model(session: session))
		self.name = name
	}

	var body: some View {
		List {
			Picker("Source", selection: $model.source) {
				ForEach(Source.allCases, id: \.self) { source in Text(source.rawValue).tag(source) }
			}
			if model.stale {
				Button(model.picks == nil ? "Retry Discover" : "Showing cached picks. Retry") { retry = UUID() }
			}
			if model.pending {
				Section {
					Button("Check Pending Changes") { check = Task { await model.checkPending() } }.disabled(model.busy)
				} footer: {
					Text("Checking the library and exclusions won’t repeat any changes.")
				}
			}
			if !model.actionable.isEmpty {
				Section("Selected across all sources: \(model.actionable.count)") {
					Button("Review Additions", systemImage: "plus.circle") { model.beginReview(.add) }
					Button("Review Exclusions", systemImage: "minus.circle") { model.beginReview(.exclude) }
					Button("Clear Selection", action: model.clearSelection)
				}.disabled(!model.ready)
			}
			if model.busy { ProgressView("Checking Radarr…") }
			if model.picks != nil {
				let visible = model.visible
				if visible.isEmpty {
					ContentUnavailableView {
						Label("No picks yet", systemImage: "sparkles")
					} description: {
						if model.source == .lists {
							Text("Enable an import list in Radarr or choose another source.")
						} else { Text("Try another source or refresh later.") }
					}
				}
				ForEach(visible) { pick in row(pick) }
			}
			#if !os(iOS)
				if let problem = model.problem, model.review == nil { errorCard(problem) }
			#endif
		}
		.navigationTitle("Discover")
		.toolbar { Button("Refresh", systemImage: "arrow.clockwise") { retry = UUID() }.disabled(model.busy) }
		.task(id: phase == .active ? retry : nil) { if phase == .active { await model.refresh() } }
		.refreshable { await model.refresh() }
		.radarrUpdates(model.session, .movies, busy: { model.busy || model.review != nil }, refresh: {
			await model.refresh()
		})
		.onDisappear { check?.cancel() }
		.sheet(item: $model.review) { review in
			if let first = review.movies.first {
				DiscoverReview(model: model, name: name, review: review, first: first)
			}
		}
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
	}

	private func errorCard(_ problem: Model.Problem) -> some View {
		ErrorPanelCard(error: problem) { model.problem = nil }
	}

	private func row(_ pick: DiscoverMovie) -> some View {
		let movie = pick.movie
		let outcome = model.results[pick.id]
		let selected = model.selected.contains { $0.id == pick.id }
		let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
		let sources = Source.allCases.filter { $0 != .all && $0.includes(pick) }.map(\.rawValue)
		return Button { model.toggle(pick) } label: {
			layout {
				PublicArtwork(url: movie.poster, maxPixels: 400) { image in
					image.resizable().scaledToFit()
				} placeholder: {
					Image(systemName: "film").foregroundStyle(.secondary)
				}.frame(width: 60, height: 90).clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
				VStack(alignment: .leading, spacing: 4) {
					Text(movie.displayTitle).font(.headline)
					if let year = movie.displayYear { Text(year) }
					if !sources.isEmpty { Text(sources.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary) }
					if let outcome { Text(outcome.rawValue).font(.subheadline.bold()) }
				}.frame(maxWidth: .infinity, alignment: .leading)
				if outcome == nil || outcome == .failed {
					Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(.tint)
						.accessibilityHidden(true)
				}
			}.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.accessibilityAddTraits(selected ? .isSelected : [])
		.disabled(model.busy || model.stale || (outcome != nil && outcome != .failed))
	}
}

private struct DiscoverReview: View {
	let model: Discover.Model
	let name: String
	let review: Discover.Review
	private var action: Discover.Action { review.action }
	@State private var settings: MovieAdd.Model
	@State private var retry = UUID()
	@State private var operation: Task<Void, Never>?
	@Environment(\.dismiss) private var dismiss

	init(model: Discover.Model, name: String, review: Discover.Review, first: LookupMovie) {
		self.model = model
		self.name = name
		self.review = review
		_settings = State(initialValue: MovieAdd.Model(session: model.session, movie: first))
	}

	var body: some View {
		NavigationStack {
			Form {
				LabeledContent("Radarr", value: name)
				Section("Selected movies (\(review.movies.count))") {
					ForEach(review.movies) { movie in
						VStack(alignment: .leading) {
							Text(movie.displayTitle).font(.headline)
							Text([movie.displayYear, "TMDB \(movie.id)"].compactMap { $0 }.joined(separator: " · "))
								.foregroundStyle(.secondary)
						}
					}
				}
				if action == .add {
					if let choices = settings.choices {
						MovieAddSettings(model: settings, name: name, choices: choices, allowCollection: false)
					}
					if settings.busy { ProgressView("Loading options…") }
					Button("Refresh Options") { retry = UUID() }.disabled(settings.busy)
					Button(settings.search ? "Add and Search Selected Movies" : "Add Selected Movies", action: submit)
						.disabled(!settings.settingsReady)
				} else {
					Section {
						Text("Exclude these movies from all import lists on \(name). No movies or files will be deleted.")
						Button("Exclude Selected Movies", role: .destructive, action: submit)
					}
				}
				#if !os(iOS)
					if let problem = settings.problem { errorCard(problem) }
				#endif
			}
			.disabled(operation != nil)
			.navigationTitle("Review: \(action.rawValue)")
			.toolbar {
				if operation != nil { ProgressView("Checking Radarr…") }
				Button(operation == nil ? "Cancel" : "Stop Remaining") {
					operation?.cancel()
					dismiss()
				}
			}
			.task(id: retry) { if action == .add { await settings.load() } }
			#if os(iOS)
				.panel(item: $settings.problem) { errorCard($0) }
			#endif
		}
		#if os(iOS)
			.interactiveDismissDisabled(operation != nil)
		#endif
		.onDisappear { operation?.cancel() }
	}

	private func errorCard(_ problem: MovieAdd.Model.Problem) -> some View {
		ErrorPanelCard(error: problem) { settings.problem = nil }
	}

	private func submit() {
		guard operation == nil, let confirmed = model.confirm(action, settings: settings) else { return }
		operation = Task {
			await confirmed()
			if !Task.isCancelled { operation = nil }
		}
	}
}
