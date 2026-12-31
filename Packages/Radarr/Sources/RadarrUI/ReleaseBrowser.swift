import CommonArrUI
import CommonUI
import RadarrAPI
import SwiftUI

struct ReleaseBrowser: View {
	let scope: ReleaseScope
	let movieTitle: String?
	@State private var model: Model
	@State private var reload: UUID? = UUID()
	@Environment(\.scenePhase) private var phase

	init(session: RadarrSession, scope: ReleaseScope, movieTitle: String? = nil) {
		self.scope = scope
		self.movieTitle = movieTitle
		_model = State(initialValue: Model(session: session))
	}

	var body: some View {
		List {
			if let movieTitle { Text(movieTitle).font(.headline).privacySensitive() }
			#if !os(iOS)
				if let problem = model.problem { errorCard(problem) }
			#endif
			if model.failed {
				Button(action: retry) {
					Label(model.isStale ? "Results may be outdated. Retry" : "Releases unavailable. Retry",
						systemImage: "exclamationmark.triangle")
				}.disabled(model.loading)
			}
			if model.loading || (model.items == nil && !model.failed) {
				ProgressView(scope == .rss ? "Fetching RSS releases…" : "Searching indexers…")
			}
			if let items = model.items { results(items) }
		}
		.navigationTitle(scope == .rss ? "Recent RSS Releases" : "Interactive Search")
		.toolbar {
			Button("Refresh releases", systemImage: "arrow.clockwise", action: retry).disabled(model.loading)
			ActivityFilters(value: $model.options, baseline: Options()) { draft in
				Picker("Show", selection: draft.filter) {
					Text("All releases").tag(Options.Filter.all)
					Text("Approved").tag(Options.Filter.approved)
					Text("Rejected").tag(Options.Filter.rejected)
					Text("Torrent").tag(Options.Filter.torrent)
					Text("Usenet").tag(Options.Filter.usenet)
				}
				Picker("Sort by", selection: draft.order) {
					Text("Radarr priority").tag(Options.Order.priority)
					Text("Newest first").tag(Options.Order.newest)
					Text("Smallest first").tag(Options.Order.smallest)
					Text("Highest score").tag(Options.Order.score)
					Text("Most seeders").tag(Options.Order.seeders)
				}
			}
		}
		.refreshable { await model.load(scope) }
		.task(id: phase == .active ? reload : nil) {
			guard phase == .active, let reload else { return }
			await model.load(scope)
			if !Task.isCancelled, self.reload == reload { self.reload = nil }
		}
		.navigationDestination(item: $model.selected) { id in
			if let row = model.selectedItem, row.id == id {
				ReleaseInspection(row: row, stale: model.isStale, review: model.review)
			} else {
				ContentUnavailableView("Release no longer listed", systemImage: "magnifyingglass")
			}
		}
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
	}

	private func retry() {
		model.problem = nil
		reload = UUID()
	}

	private func errorCard(_ problem: ConnectionForm.Model.Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: "Retry", primaryButtonAction: retry)
	}

	@ViewBuilder private func results(_ items: [ReleaseResult]) -> some View {
		let rows = model.options.visible(items)
		if items.isEmpty {
			ContentUnavailableView("No releases found", systemImage: "magnifyingglass")
		} else if rows.isEmpty {
			ContentUnavailableView("No matching releases", systemImage: "line.3.horizontal.decrease.circle")
			Button("Clear filters") { model.options = Options() }
		} else {
			Section {
				ForEach(rows) { row in
					Button { model.selected = row.id } label: {
						ReleaseRow(row: row)
					}.buttonStyle(.plain)
				}
			} header: {
				if items.allSatisfy(\.isRejected) { Text("All releases rejected") }
			}
		}
	}
}

private struct ReleaseRow: View {
	let row: ReleaseResult
	var body: some View {
		let facts = [row.quality?.quality?.name, row.size?.formatted(.byteCount(style: .file)), row.ageLabel]
		let source = [row.indexer, row.protocol?.capitalized, row.customFormatScore.map { "Score \($0)" }]
		VStack(alignment: .leading, spacing: 5) {
			Text(row.title ?? "Untitled release").font(.headline).lineLimit(2)
			let summary = facts.compactMap { $0 }.joined(separator: " · ")
			let origin = source.compactMap { $0 }.joined(separator: " · ")
			if !summary.isEmpty { Text(summary) }
			if !origin.isEmpty { Text(origin) }
			if let peers = row.peerSummary { Text(peers).foregroundStyle(.secondary) }
			if row.isRejected {
				Label(row.decision, systemImage: "exclamationmark.triangle")
				if let reason = row.rejections?.first { Text(reason).foregroundStyle(.secondary).lineLimit(2) }
			} else if row.approved == true {
				Label(row.decision, systemImage: "checkmark.circle")
			}
		}
		.font(.subheadline)
		.padding(.vertical, 4)
		.frame(maxWidth: .infinity, alignment: .leading)
		.contentShape(Rectangle())
		.accessibilityElement(children: .combine)
		.privacySensitive()
	}
}

private struct ReleaseInspection: View {
	let row: ReleaseResult
	let stale: Bool
	let review: ReleaseReview.Model?
	var body: some View {
		List {
			if stale { Label("Results may be outdated", systemImage: "exclamationmark.triangle") }
			Text(row.title ?? "Untitled release").font(.headline)
			Section {
				LabeledContent("Decision", value: row.decision)
				if let reasons = row.rejections {
					ForEach(reasons.indices, id: \.self) { Text(reasons[$0]) }
				}
			}
			if let review {
				ReleaseReview(model: review)
			} else {
				Text("Results changed. Return to the list and select a release again.")
			}
			Section("Release") {
				if let name = row.quality?.quality?.name { LabeledContent("Quality", value: name) }
				if let size = row.size { LabeledContent("Size", value: size.formatted(.byteCount(style: .file))) }
				if let age = row.ageLabel { LabeledContent("Age", value: age) }
				if let source = row.indexer { LabeledContent("Indexer", value: source) }
				if let group = row.releaseGroup { LabeledContent("Release group", value: group) }
				if let kind = row.protocol { LabeledContent("Protocol", value: kind.capitalized) }
				if let peers = row.peerSummary { Text(peers) }
				values("Languages", row.languages?.compactMap(\.name))
				values("Flags", row.indexerFlags)
				values("Custom formats", row.customFormats?.compactMap(\.name))
				if let score = row.customFormatScore { LabeledContent("Custom format score", value: score.formatted()) }
			}
		}
		.privacySensitive()
		.navigationTitle("Release Details")
	}

	@ViewBuilder private func values(_ label: String, _ names: [String]?) -> some View {
		if let names, !names.isEmpty { LabeledContent(label, value: names.joined(separator: ", ")) }
	}
}
