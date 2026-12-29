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
	var hidden = Set<Int>()
	var notice: String?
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
		} catch { notice = "Search not confirmed. Check Sonarr before trying again." }
	}
	private func update(_ job: SonarrJob) {
		guard accepted[job.id] != nil else { return }
		if jobs[job.id]?.status == "started", job.status == "queued" { return }
		jobs[job.id] = job
		if !job.pending { accepted[job.id] = nil; revision = UUID() }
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
	var body: some View {
		VStack {
			if let notice = jobs.notice {
				HStack {
					Text(notice); Spacer(); Button("Dismiss", systemImage: "xmark") { jobs.notice = nil }.labelStyle(.iconOnly)
				}
				.padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
			}
			ForEach(jobs.jobs.values.filter { !jobs.hidden.contains($0.id) }.sorted { $0.id > $1.id }.prefix(2)) { job in
				HStack {
					if job.pending { ProgressView() }
					VStack(alignment: .leading) {
						Text("\(job.displayTitle) · \(job.status.capitalized)").font(.subheadline.bold())
						if let message = job.message { Text(message).font(.caption).lineLimit(2) }
						if job.status == "completed" { Text("Search finished. Check Queue for downloads.").font(.caption) }
					}
					Spacer()
					if job.status == "queued" { Button("Cancel") { Task { await jobs.cancel(job.id) } } }
					Button("Dismiss", systemImage: "xmark") { _ = jobs.hidden.insert(job.id) }.labelStyle(.iconOnly).frame(
						minWidth: 44, minHeight: 44)
				}.padding(.horizontal).padding(.vertical, 6).background(
					.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
			}
		}.padding(.horizontal)
	}
}
