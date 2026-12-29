import SonarrAPI
import SwiftUI

@Observable @MainActor final class ServerSnapshot<Value: Sendable> {
	private(set) var value: Value?
	private(set) var fetched: Date?
	private(set) var problem: Problem?
	private(set) var loading = false
	private var token = UUID()
	func refresh(_ read: () async throws -> Value) async {
		let id = UUID()
		token = id
		loading = true
		defer { if token == id { loading = false } }
		do {
			let result = try await read()
			guard token == id, !Task.isCancelled else { return }
			value = result
			fetched = Date()
			problem = nil
		} catch { if token == id && !Task.isCancelled { problem = Problem(error) } }
	}
}

struct ServerSection<Value: Sendable, Content: View>: View {
	let title: String
	let snapshot: ServerSnapshot<Value>
	let refresh: () async -> Void
	@ViewBuilder let content: (Value) -> Content
	var body: some View {
		Section {
			if let problem = snapshot.problem { ProblemView(problem: problem) { Task { await refresh() } } }
			if let data = snapshot.value { content(data) }
		} header: {
			HStack {
				Text(title)
				Spacer()
				if snapshot.loading {
					ProgressView()
				} else {
					Button {
						Task { await refresh() }
					} label: {
						Image(systemName: "arrow.clockwise")
					}.accessibilityLabel("Refresh \(title)")
				}
			}
		} footer: {
			if let date = snapshot.fetched {
				TimelineView(.periodic(from: date, by: 60)) { context in
					let stale = snapshot.problem != nil || context.date.timeIntervalSince(date) > 300
					Text("\(stale ? "Stale data" : "Updated") · \(date.formatted())")
				}
			}
		}
	}
}

struct ServerOverview: View {
	let client: Client
	let jobs: Jobs
	@State private var aggregate: LibraryStats?
	@State var support: Client.Compatibility?
	@State private var status = ServerSnapshot<HostStatus>()
	@State private var health = ServerSnapshot<[HealthNotice]>()
	@State private var disks = ServerSnapshot<[Mount]>()
	@State private var reachable = ServerSnapshot<Bool>()
	var body: some View {
		List {
			ServerSection(title: "Connection", snapshot: reachable, refresh: ping) { _ in Text("Ping reachable") }
			ServerSection(title: "Authenticated status", snapshot: status, refresh: readStatus) { host in
				LabeledContent(host.instanceName ?? "Sonarr", value: host.version)
				field("Branch", host.branch)
				if let aggregate { NavigationLink("Library Statistics") { StatisticsView(client: client, initial: aggregate) } }
				if host.version.hasPrefix("5.") {
					Text(
						support == .previewReads
							? "Preview reads available. Writes use v3." : "Preview reads unavailable. Using v3.")
				}
				field("Build", host.buildTime)
				if let started = host.started { LabeledContent("Running since") { Text(started, style: .relative) } }
				field("System", host.osName, host.osVersion)
				field("Runtime", host.runtimeName, host.runtimeVersion)
				field("Database", host.databaseType, host.databaseVersion)
				field("Package", host.packageAuthor, host.packageVersion)
				if host.isDocker == true { Text("Docker container") }
				field("Application", host.startupPath)
				field("Data", host.appData)
			}
			ServerSection(title: "Health", snapshot: health, refresh: readHealth) { notices in
				if notices.isEmpty && health.problem == nil && status.problem == nil && status.value != nil {
					Text("No warnings at last check")
				}
				ForEach(notices.indices, id: \.self) { index in
					let item = notices[index]
					VStack(alignment: .leading, spacing: 6) {
						Text("\(item.type.capitalized) · \(item.source)").font(.headline)
						Text(HistoryEvent.safe(item.message))
						if let url = item.documentation { Link("Troubleshooting", destination: url) }
						let source = item.source.lowercased()
						if source.contains("disk") || source.contains("folder") {
							NavigationLink("Root Folders") { RootFoldersView(client: client) }
						}
					}
				}
			}
			Button("Run Health Check") { Task { await jobs.submit(.checkHealth) } }
				.disabled(jobs.busy(.checkHealth))
				.actionProgress(jobs.busy(.checkHealth), "Checking server health")
			ServerSection(title: "Storage by mount", snapshot: disks, refresh: readDisks) { mounts in
				ForEach(mounts.indices, id: \.self) { index in
					let disk = mounts[index]
					VStack(alignment: .leading) {
						Text(disk.path).font(.headline)
						if disk.available {
							ProgressView(value: Double(disk.totalSpace - disk.freeSpace), total: Double(disk.totalSpace))
							Text("\(bytes(disk.freeSpace)) free of \(bytes(disk.totalSpace))")
						} else {
							Text("Capacity unavailable")
						}
					}
				}
			}
		}.navigationTitle("Server Status")
			.task { await refresh() }
			.refreshable { await refresh() }
			.task(id: jobs.busy(.checkHealth)) {
				guard jobs.busy(.checkHealth) else { return }
				while jobs.busy(.checkHealth) && !Task.isCancelled {
					await jobs.refresh()
					if jobs.busy(.checkHealth) { try? await Task.sleep(for: .seconds(3)) }
				}
			}
			.onChange(of: jobs.revision) { Task { await readHealth() } }
			.onChange(of: jobs.healthRevision) { Task { await readHealth() } }
			.safeAreaInset(edge: .bottom) { JobBanner(jobs: jobs) }
	}
	private func bytes(_ value: Int64) -> String { value.formatted(.byteCount(style: .file)) }
	private func ping() async {
		await reachable.refresh {
			try await client.ping(); return true
		}
	}
	private func readStatus() async {
		await status.refresh { try await client.hostStatus() }
		aggregate = nil
		if status.value?.version.hasPrefix("5.") == true {
			support = try? await client.compatibility()
			if support == .previewReads { aggregate = try? await client.statistics(StatsFilter()) }
		}
	}
	private func readHealth() async { await health.refresh { try await client.health() } }
	private func readDisks() async { await disks.refresh { try await client.storage() } }
	private func refresh() async {
		async let pingCall: Void = ping()
		async let statusCall: Void = readStatus()
		async let healthCall: Void = readHealth()
		async let diskCall: Void = readDisks()
		_ = await (pingCall, statusCall, healthCall, diskCall)
	}
	@ViewBuilder private func field(_ label: String, _ values: String?...) -> some View {
		let text = values.compactMap { $0 }.joined(separator: " ")
		if !text.isEmpty { LabeledContent(label, value: text) }
	}
}
