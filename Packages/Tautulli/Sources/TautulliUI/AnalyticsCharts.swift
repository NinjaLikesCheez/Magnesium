import CommonUI
import SwiftUI
import TautulliAPI

struct AnalyticsCharts: View {
	let client: TautulliClient
	let days: Int
	@State private var graph = AnalyticsGraph.concurrency
	@State private var revision = UUID()

	var body: some View {
		List {
			Section {
				Picker("Chart", selection: $graph) {
					ForEach(AnalyticsGraph.allCases, id: \.self) { Text($0.title).tag($0) }
				}
				Text(graph == .months ? "All libraries · Last 12 months" : "All libraries · Last \(days) days")
			} footer: {
				Text("Server calendar. Clock changes may skip or repeat hours. Missing samples are not zero.")
			}
			BrowserRead {
				try await client.analyticsGraph(graph, days: days)
			} content: { data in
				Buckets(client: client, days: days, graph: graph, data: data)
			}.id("\(revision)-\(graph.rawValue)")
		}
		.navigationTitle("Usage Charts")
		.refreshable { revision = UUID() }
		.privacySensitive()
	}
}

private struct Buckets: View {
	let client: TautulliClient
	let days: Int
	let graph: AnalyticsGraph
	let data: AnalyticsData
	@State private var series: Int

	init(client: TautulliClient, days: Int, graph: AnalyticsGraph, data: AnalyticsData) {
		self.client = client
		self.days = days
		self.graph = graph
		self.data = data
		let summary = graph == .concurrency ? "Max. Concurrent Streams" : "Total"
		_series = State(initialValue: data.names.firstIndex(of: summary) ?? 0)
	}

	var body: some View {
		let points = data.points(series: series)
		let maximum = max(points.compactMap(\.value).max() ?? 0, 1)
		if !data.names.isEmpty {
			Picker("Series", selection: $series) {
				ForEach(Array(data.names.enumerated()), id: \.offset) { index, name in Text(name).tag(index) }
			}
		}
		if points.isEmpty {
			ContentUnavailableView("No samples", systemImage: "chart.bar")
		} else {
			Section {
				ForEach(points) { point in
					let scope = AnalyticsHistory(graph: graph, point: point, days: days)
					let label = point.category.isEmpty ? "Unknown" : point.category
					NavigationLink {
						AnalyticsPlays(client: client, scope: scope, label: "\(label) · \(point.series)")
					} label: {
						bucket(point, label: label, maximum: maximum)
					}
					.disabled(point.value == nil)
				}
			} header: {
				Text(graph == .concurrency ? "Peak simultaneous streams" : "Plays")
			} footer: {
				Text(graph.note)
			}
		}
	}

	// Each bar doubles as a table row; the value and category remain readable without color or bar length.
	private func bucket(_ point: AnalyticsPoint, label: String, maximum: Int) -> some View {
		let unit = graph == .concurrency ? "peak streams" : "plays"
		let value = point.value?.formatted() ?? "Not reported"
		return VStack(alignment: .leading, spacing: 6) {
			LabeledContent(label, value: value).monospacedDigit()
			if let count = point.value {
				GeometryReader { proxy in
					Capsule().fill(.tint).frame(width: proxy.size.width * CGFloat(count) / CGFloat(maximum))
				}.frame(height: 8)
			}
		}
		.accessibilityElement(children: .ignore)
		.accessibilityLabel("\(label), \(point.series), \(unit): \(value)")
	}
}

private extension AnalyticsGraph {
	var title: String {
		switch self {
		case .concurrency: "Concurrent streams"
		case .dates: "Daily plays"
		case .weekdays: "Day of week"
		case .hours: "Hour of day"
		case .months: "Monthly plays"
		case .source: "Source resolution"
		case .output: "Stream resolution"
		case .decisions: "Stream decisions"
		case .platforms: "Top platforms"
		case .viewers: "Top viewers"
		case .platformDecisions: "Decisions by platform"
		case .viewerDecisions: "Decisions by viewer"
		}
	}

	var note: String {
		switch self {
		case .concurrency: "Peaks occur independently. Do not add them. History lists starts, not overlapping streams."
		case .source, .output: "Source and output are separate totals. History filters by decision, not resolution."
		case .hours: "History can filter by media type, not hour."
		case .platforms, .platformDecisions: "History cannot filter by platform. Only period and series filters apply."
		case .viewers, .viewerDecisions: "Labels are not viewer IDs. History includes all viewers for this series."
		default: "Select a row for recorded plays. Only reported categories are shown."
		}
	}
}
