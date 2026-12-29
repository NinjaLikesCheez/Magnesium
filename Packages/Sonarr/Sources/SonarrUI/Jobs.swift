import SonarrAPI
import SwiftUI

@Observable @MainActor final class Jobs {
	private let client: Client
	private let defaults: UserDefaults
	private let key: String
	private var accepted: [Int: SearchCommand] {
		didSet { defaults.set(try? JSONEncoder().encode(accepted), forKey: key) }
	}
	private var sending = Set<SearchCommand>()
	private var cancelling = Set<Int>()
	private(set) var jobs: [Int: SonarrJob] = [:]
	private(set) var revision = UUID()
	var healthRevision = UUID()
	var hidden = Set<Int>()
	var notice: String? {
		didSet { if notice != oldValue { noticeID = UUID() } }
	}
	private(set) var noticeID = UUID()
	func expireNotice(_ token: UUID, pause: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async {
		do { try await pause(.seconds(5)) } catch { return }
		if !Task.isCancelled, token == noticeID { notice = nil }
	}
	func expire(_ job: SonarrJob, pause: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async {
		guard !job.pending else { return }
		do { try await pause(.seconds(5)) } catch { return }
		guard !Task.isCancelled, jobs[job.id]?.status == job.status else { return }
		dismiss(job)
	}
	func dismiss(_ job: SonarrJob) {
		if job.pending { hidden.insert(job.id) } else { jobs[job.id] = nil; hidden.remove(job.id) }
	}
	static func key(_ id: UUID) -> String { "Sonarr.jobs.\(id)" }
	init(id: UUID, client: Client, defaults: UserDefaults) {
		self.client = client
		self.defaults = defaults
		key = Self.key(id)
		accepted =
			defaults.data(forKey: Self.key(id)).flatMap { try? JSONDecoder().decode([Int: SearchCommand].self, from: $0) }
			?? [:]
	}
	func busy(_ command: SearchCommand) -> Bool { sending.contains(command) || accepted.values.contains(command) }
	func submit(_ command: SearchCommand) async {
		guard !busy(command) else { return }
		sending.insert(command)
		defer { sending.remove(command) }
		do {
			let job = try await client.submit(command)
			accepted[job.id] = command
			hidden.remove(job.id)
			update(job)
		} catch {
			notice =
				command == .clearBlocklist
				? "Clear not confirmed. Check the blocklist." : "Command not confirmed. Check Sonarr before trying again."
		}
	}
	func tracking(_ id: Int) -> Bool { accepted[id] != nil }
	func trackImport(_ job: SonarrJob) {
		accepted[job.id] = .importTracking
		hidden.remove(job.id)
		update(job)
	}
	private func update(_ job: SonarrJob) {
		guard accepted[job.id] != nil else { return }
		if jobs[job.id]?.status == "started", job.status == "queued" { return }
		jobs[job.id] = job
		if !job.pending {
			accepted[job.id] = nil
			if hidden.remove(job.id) != nil { jobs[job.id] = nil }
			revision = UUID()
		}
	}
	func refresh() async {
		guard !accepted.isEmpty else { return }
		let ids = Array(accepted.keys)
		let listed = try? await client.commands()
		for id in ids where !Task.isCancelled && accepted[id] != nil {
			if let job = listed?.first(where: { $0.id == id }) { update(job) } else { await detail(id) }
		}
	}
	private func detail(_ id: Int) async {
		do {
			let job = try await client.command(id)
			if !Task.isCancelled { update(job) }
		} catch Failure.path {
			guard accepted[id] != nil else { return }
			accepted[id] = nil
			jobs[id] = nil
			hidden.remove(id)
			notice = "Command \(id) expired. Outcome unknown."
			revision = UUID()
		} catch { if !Task.isCancelled { notice = "Unable to update command status." } }
	}
	func cancel(_ id: Int) async {
		guard jobs[id]?.status == "queued", cancelling.insert(id).inserted else { return }
		defer { cancelling.remove(id) }
		do { try await client.cancelQueued(id) } catch Failure.server(409) {} catch {
			notice = "Cancellation not confirmed."
		}
		await detail(id)
	}
	func watch(pause: () async throws -> Void = { try await Task.sleep(for: .seconds(4)) }) async {
		while !Task.isCancelled {
			await refresh()
			do { try await pause() } catch { return }
		}
	}
}

private extension SonarrJob {
	var displayTitle: String {
		switch name {
		case "CheckHealth": "Health check"
		case "ClearBlocklist": "Clear blocklist"
		case "ManualImport": "Manual import"
		case "DownloadedEpisodesScan": "Automatic import"
		case "EpisodeSearch": "Episode search"
		case "SeasonSearch": "Season search"
		case "SeriesSearch": "Series search"
		case "MissingEpisodeSearch": "Missing episodes"
		case "CutoffUnmetEpisodeSearch": "Cutoff upgrades"
		default: name
		}
	}
}

struct JobBanner: View {
	let jobs: Jobs
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	private var visible: [SonarrJob] {
		jobs.jobs.values.filter { !jobs.hidden.contains($0.id) }.sorted { $0.id > $1.id }
	}
	var body: some View {
		let token = jobs.noticeID
		VStack(spacing: 8) {
			if let notice = jobs.notice {
				Toast(title: "Sonarr", detail: notice, dismiss: { jobs.notice = nil })
					.task(id: token) { await jobs.expireNotice(token) }
			}
			ForEach(visible.prefix(2)) { job in
				Toast(
					title: job.displayTitle, detail: job.message, job: job, cancel: { Task { await jobs.cancel(job.id) } },
					dismiss: { jobs.dismiss(job) }
				)
				.task(id: job.status) { await jobs.expire(job) }
			}
		}
		.padding(.horizontal, 12)
		.animation(reduceMotion ? nil : .snappy, value: visible.map(\.id))
		.animation(reduceMotion ? nil : .snappy, value: token)
	}
}

private struct Toast: View {
	let title: String
	let detail: String?
	var job: SonarrJob?
	var cancel: (() -> Void)?
	let dismiss: () -> Void
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	private var status: String {
		switch job?.status {
		case "started": "In progress"
		case "completed": job?.result == "unsuccessful" ? "No files imported" : "Complete"
		case "cancelled": "Cancelled"
		default: job?.status.capitalized ?? ""
		}
	}
	private var color: Color {
		switch job?.status {
		case "completed": .green
		case "cancelled": .secondary
		case "started", "queued": .accentColor
		default: .orange
		}
	}
	private var icon: String {
		switch job?.status {
		case "completed": "checkmark"
		case "cancelled": "minus"
		case "queued": "clock"
		default: "exclamationmark.triangle"
		}
	}
	var body: some View {
		HStack(spacing: 10) {
			ZStack {
				Circle().fill(color.opacity(0.14))
				if job?.status == "started" {
					ProgressView().controlSize(.small)
				} else {
					Image(systemName: icon).font(.subheadline.bold()).foregroundStyle(color)
				}
			}.frame(width: 34, height: 34).accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 2) {
				Text(title).font(.subheadline.weight(.semibold))
				if !status.isEmpty { Text(status).font(.caption.weight(.medium)).foregroundStyle(.secondary) }
				if let detail, !detail.isEmpty, detail.lowercased() != status.lowercased() {
					Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
				}
			}.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
			if job?.status == "queued", let cancel {
				Button("Cancel", action: cancel).buttonStyle(.bordered).controlSize(.small).frame(minHeight: 44)
			}
			Button(action: dismiss) {
				Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical).font(.title3)
					.frame(width: 44, height: 44).contentShape(Rectangle())
			}.accessibilityLabel("Dismiss").buttonStyle(.plain).foregroundStyle(.secondary)
		}
		.padding(.leading, 14).padding(.trailing, 4).padding(.vertical, 8)
		.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
		.overlay { RoundedRectangle(cornerRadius: 22).stroke(.primary.opacity(0.09), lineWidth: 0.5) }
		.transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
	}
}
