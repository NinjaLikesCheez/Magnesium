import CommonUI
import SwiftUI
import TautulliAPI

public struct DiagnosticsView: View {
	private let client: TautulliClient
	@State private var problem: Problem?
	@State private var refresh = UUID()

	public init(client: TautulliClient) { self.client = client }

	public var body: some View {
		List {
			ForEach(DiagnosticService.allCases, id: \.self) { service in
				ServiceSection(client: client, service: service, refresh: refresh, problem: $problem)
			}
			Section("Delivery") {
				ForEach(DiagnosticChannel.allCases, id: \.self) { channel in
					NavigationLink(channel.title) { DeliveryView(client: client, channel: channel) }
				}
			}
		}
		.navigationTitle("Diagnostics")
		.toolbar {
			Button("Refresh Status", systemImage: "arrow.clockwise") { refresh = UUID() }
		}
		.panel(item: $problem) { error in
			ErrorPanelCard(error: error, primaryButtonTitle: "Dismiss") { problem = nil }
		}
	}

	@MainActor @Observable
	final class Model<Value: Sendable> {
		private(set) var value: Value?
		private(set) var received: Date?
		private(set) var loading = false
		private var generation = UUID()
		var problem: Problem?
		var page = 0

		func isExpired(at date: Date) -> Bool where Value == DiagnosticUpdate {
			guard let received else { return true }
			return date.timeIntervalSince(received) >= 3600
		}

		func load(_ fetch: @MainActor () async throws -> Value) async {
			guard !Task.isCancelled else { return }
			let ticket = UUID()
			generation = ticket
			loading = true
			problem = nil
			value = nil
			received = nil
			page = 0
			defer { if generation == ticket { loading = false } }
			do {
				let result = try await fetch()
				guard ticket == generation, !Task.isCancelled else { return }
				value = result
				received = .now
			} catch is CancellationError {
				return
			} catch {
				guard ticket == generation, !Task.isCancelled else { return }
				problem = Problem(error)
			}
		}

		func lines(level: DiagnosticLine.Level?, since: Date) -> [DiagnosticLine] where Value == [DiagnosticLine] {
			(value ?? []).filter { $0.date >= since && (level == nil || $0.level == level) }
		}
	}

	static func share(_ rows: [DiagnosticLine], service: DiagnosticService) -> String {
		let lines = rows.map { "\($0.date.formatted(.iso8601)) \($0.level.rawValue)" }
		return ([service.title] + lines).joined(separator: "\n")
	}

	static func filtered(
		_ rows: [DiagnosticAttempt], agent: Int?, since: Date, failuresOnly: Bool
	) -> [DiagnosticAttempt] {
		rows.filter {
			$0.date >= since && (agent == nil || $0.agentID == agent) && (!failuresOnly || $0.success == false)
		}
	}
}

private extension DiagnosticService {
	var title: String { self == .plex ? "Plex" : "Tautulli" }
}

private extension DiagnosticChannel {
	var title: String { self == .notifications ? "Notifications" : "Newsletters" }
}

private struct ServiceSection: View {
	let client: TautulliClient
	let service: DiagnosticService
	let refresh: UUID
	@Binding var problem: Problem?
	@State private var status = DiagnosticsView.Model<DiagnosticStatus>()
	@State private var update = DiagnosticsView.Model<DiagnosticUpdate>()
	@State private var check: UUID?

	var body: some View {
		Section(service.title) {
			if status.loading {
				ProgressView("Checking status")
			} else if let result = status.value {
				if service == .tautulli {
					LabeledContent("Status", value: "Connected")
					LabeledContent("Installed", value: result.installed ?? "Unknown")
				} else {
					LabeledContent("Status", value: result.online.map { $0 ? "Connected" : "Offline" } ?? "Unknown")
				}
			} else {
				Text("Status unavailable").foregroundStyle(.secondary)
			}
			if let result = update.value, let date = update.received {
				TimelineView(.periodic(from: date, by: 60)) { context in
					VStack(alignment: .leading) {
						if update.isExpired(at: context.date) {
							Text("Version check expired")
						} else {
							Text(result.available ? "Update available" : "No update reported")
							if let release = result.release { Text("Latest release: \(release)") }
						}
						Text("Checked \(date, style: .relative) ago").font(.caption).foregroundStyle(.secondary)
					}
				}
			} else if update.loading {
				ProgressView("Checking version")
			} else if update.problem != nil {
				Text("Version check unavailable").foregroundStyle(.secondary)
			}
			Button("Check for \(service.title) Updates") { check = UUID() }
				.disabled(update.loading || (service == .plex && status.value?.online == false))
			NavigationLink("\(service.title) Logs") { LogView(client: client, service: service) }
		}
		.task(id: refresh) {
			await status.load { try await client.diagnosticStatus(service) }
			if let error = status.problem, !Task.isCancelled { problem = error }
		}
		.task(id: check) {
			guard check != nil else { return }
			await update.load { try await client.diagnosticUpdate(service) }
			guard !Task.isCancelled else { return }
			if let error = update.problem { problem = error }
			check = nil
		}
	}
}

private enum Interval: String, CaseIterable {
	case all = "All recent", hour = "Last hour", day = "Last 24 hours", week = "Last 7 days"

	var since: Date {
		switch self {
		case .all: .distantPast
		case .hour: Date.now.addingTimeInterval(-3600)
		case .day: Date.now.addingTimeInterval(-86400)
		case .week: Date.now.addingTimeInterval(-604800)
		}
	}
}

private struct IntervalPicker: View {
	@Binding var interval: Interval

	var body: some View {
		Picker("Time", selection: $interval) {
			ForEach(Interval.allCases, id: \.self) { Text($0.rawValue).tag($0) }
		}
	}
}

private struct LogView: View {
	let client: TautulliClient
	let service: DiagnosticService
	@State private var model = DiagnosticsView.Model<[DiagnosticLine]>()
	@State private var level: DiagnosticLine.Level?
	@State private var interval = Interval.all
	private let size = 25

	var body: some View {
		let matches = model.lines(level: level, since: interval.since)
		let page = min(model.page, max(0, matches.count - 1) / size)
		let rows = Array(matches.dropFirst(page * size).prefix(size))
		List {
			Section {
				Picker("Severity", selection: $level) {
					Text("All").tag(nil as DiagnosticLine.Level?)
					ForEach(DiagnosticLine.Level.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
				}
				IntervalPicker(interval: $interval)
			} footer: {
				Text("Latest 200 lines. Times assume the device time zone. Messages and invalid lines are omitted.")
			}
			if model.loading {
				ProgressView("Reading log")
			} else if model.value == nil {
				Text("Log unavailable. Check logging settings and pull to refresh.")
			} else if rows.isEmpty {
				Text("No matching log entries")
			} else {
				Section("Page \(page + 1)") {
					ForEach(rows.indices, id: \.self) { index in
						let time = rows[index].date.formatted(date: .numeric, time: .standard)
						LabeledContent(rows[index].level.rawValue, value: time)
					}
					if page > 0 { Button("Newer") { model.page = page - 1 } }
					if (page + 1) * size < matches.count { Button("Older") { model.page = page + 1 } }
					ShareLink("Share Times and Severity", item: DiagnosticsView.share(rows, service: service))
				}
			}
		}
		.navigationTitle("\(service.title) Logs")
		.onChange(of: interval) { model.page = 0 }
		.onChange(of: level) { model.page = 0 }
		.task { await reload() }
		.refreshable { await reload() }
		.panel(item: $model.problem) { error in
			ErrorPanelCard(error: error, primaryButtonTitle: "Dismiss") { model.problem = nil }
		}
	}

	private func reload() async {
		await model.load { try await client.diagnosticLogs(service) }
	}
}

private struct DeliveryView: View {
	let client: TautulliClient
	let channel: DiagnosticChannel
	@State private var agents = DiagnosticsView.Model<[DiagnosticAgent]>()
	@State private var attempts = DiagnosticsView.Model<[DiagnosticAttempt]>()
	@State private var problem: Problem?
	@State private var agent: Int?
	@State private var interval = Interval.all
	@State private var failuresOnly = false
	@State private var refresh = UUID()

	private var identifiers: [Int] {
		let known = (agents.value ?? []).map(\.id)
		let historical = (attempts.value ?? []).compactMap(\.agentID)
		return Set(known + historical + [agent].compactMap { $0 }).sorted()
	}

	var body: some View {
		List {
			Section {
				if agents.loading {
					ProgressView("Loading agents")
				} else if let entries = agents.value {
					if entries.isEmpty { Text("No agents configured") }
					ForEach(entries) { entry in
						LabeledContent(name(entry.id), value: state(entry))
					}
				} else {
					Text("Agent list unavailable. Check API permissions or server support.")
				}
			} header: {
				Text("Agents")
			} footer: {
				Text("Recipients and messages are hidden. Historical agents may have been removed.")
			}
			Section("Latest 200 attempts") {
				Picker("Agent", selection: $agent) {
					Text("All").tag(nil as Int?)
					ForEach(identifiers, id: \.self) { Text(name($0)).tag(Optional($0)) }
				}
				IntervalPicker(interval: $interval)
				Toggle("Failures only", isOn: $failuresOnly)
				outcomes
			}
		}
		.navigationTitle(channel.title)
		.privacySensitive()
		.toolbar {
			Button("Refresh Delivery", systemImage: "arrow.clockwise") { refresh = UUID() }
		}
		.task(id: refresh) {
			await agents.load { try await client.diagnosticAgents(channel) }
			if let error = agents.problem, !Task.isCancelled { problem = error }
		}
		.task(id: refresh) {
			await attempts.load { try await client.diagnosticAttempts(channel) }
			if let error = attempts.problem, !Task.isCancelled { problem = error }
		}
		.panel(item: $problem) { error in
			ErrorPanelCard(error: error, primaryButtonTitle: "Dismiss") { problem = nil }
		}
	}

	@ViewBuilder private var outcomes: some View {
		if attempts.loading {
			ProgressView("Loading attempts")
		} else if let rows = attempts.value {
			let visible = DiagnosticsView.filtered(rows, agent: agent, since: interval.since, failuresOnly: failuresOnly)
			if visible.isEmpty { Text(rows.isEmpty ? "No attempts recorded" : "No matching attempts") }
			ForEach(visible) { row in
				VStack(alignment: .leading) {
					Text(row.success.map { $0 ? "Sent" : "Failed" } ?? "Unknown outcome").font(.headline)
					Text(row.agentID.map { name($0) } ?? "Agent unavailable")
					Text(row.date.formatted(date: .abbreviated, time: .standard)).foregroundStyle(.secondary)
				}
				.accessibilityElement(children: .combine)
			}
		} else {
			Text("Delivery log unavailable. Check API permissions or server support.")
		}
	}

	private func name(_ identifier: Int) -> String {
		guard let entry = agents.value?.first(where: { $0.id == identifier }) else {
			return "Agent #\(identifier) (unavailable)"
		}
		let kind = entry.kind?.replacingOccurrences(of: "_", with: " ").capitalized ?? "Agent"
		return "\(kind) #\(identifier)"
	}

	private func state(_ entry: DiagnosticAgent) -> String {
		guard let active = entry.active else { return "Status unavailable" }
		if active { return "Enabled" }
		return channel == .notifications ? "Disabled: no active triggers" : "Disabled: schedule off"
	}
}
