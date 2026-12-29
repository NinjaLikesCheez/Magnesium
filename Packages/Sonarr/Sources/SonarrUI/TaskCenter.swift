import SonarrAPI
import SwiftUI

@Observable @MainActor final class TaskCenter {
	let schedule = ServerSnapshot<[ScheduledJob]>()
	let commands = ServerSnapshot<[SonarrJob]>()
	var pending: ScheduledJob?
	var cancelling: SonarrJob?
	var changing = false
	var warning: String?

	func refresh(_ client: Client) async {
		async let planned: Void = schedule.refresh { try await client.scheduledJobs() }
		async let running: Void = commands.refresh { try await client.commands() }
		_ = await (planned, running)
	}
	func active(_ item: ScheduledJob, jobs: Jobs) -> Bool {
		guard let operation = item.operation else { return true }
		return jobs.busy(.maintenance(operation))
			|| commands.value?.contains { $0.name == item.taskName && $0.pending } == true
	}
	func run(_ item: ScheduledJob, client: Client, jobs: Jobs) async {
		guard let operation = item.operation, !changing else { return }
		pending = nil
		changing = true
		warning = nil
		defer { changing = false }
		await commands.refresh { try await client.commands() }
		guard !Task.isCancelled, commands.problem == nil, !active(item, jobs: jobs) else {
			warning = "Could not verify an idle task. Nothing was submitted."
			return
		}
		await jobs.submit(.maintenance(operation))
		await refresh(client)
	}
	func cancel(_ item: SonarrJob, client: Client) async {
		guard !changing else { return }
		cancelling = nil
		changing = true
		warning = nil
		defer { changing = false }
		do {
			let fresh = try await client.command(item.id)
			guard fresh.id == item.id, fresh.name == item.name, fresh.status == "queued" else {
				warning = "The command is no longer queued."
				await refresh(client)
				return
			}
			try await client.cancelQueued(item.id)
		} catch { warning = "Cancellation not confirmed. Check current status." }
		await refresh(client)
	}
}

struct TaskCenterView: View {
	let client: Client
	let jobs: Jobs
	let name: String
	@State private var model = TaskCenter()
	@Environment(\.scenePhase) private var phase
	var body: some View {

		List {
			if let warning = model.warning { Text(warning) }
			ServerSection(title: "Commands", snapshot: model.commands, refresh: refresh) { commands in
				if !commands.contains(where: \.pending) { Text("No active commands") }
				ForEach(commands.filter(\.pending)) { job in
					VStack(alignment: .leading) {
						Text(job.name).font(.headline)
						Text(job.status.capitalized)
						if job.status == "queued" {
							Button("Cancel Command", role: .destructive) { model.cancelling = job }.disabled(model.changing)
						}
					}
				}
			}
			ServerSection(title: "Scheduled Tasks", snapshot: model.schedule, refresh: refresh) { items in
				ForEach(items) { item in
					SonarrDisclosure("\(item.name) · \(item.state(at: Date()))") {
						LabeledContent("Interval", value: "\(item.interval) min")
						LabeledContent("Last start", value: time(item.lastStartTime))
						LabeledContent("Duration", value: item.lastDuration ?? "Unknown")
						LabeledContent("Next run", value: item.interval > 0 ? time(item.nextExecution) : "Disabled")
						LabeledContent("Last result", value: outcome(item))
						if let operation = item.operation {
							Text(operation.impact).font(.footnote)
							Button("Run Now") { model.pending = item }
								.disabled(model.changing || model.active(item, jobs: jobs) || model.commands.problem != nil)
						} else {
							Text("Read only")
						}
					}
				}
			}
		}
		.navigationTitle("Tasks")
		.refreshable { await refresh() }
		.task(id: phase) {
			guard phase == .active else { return }
			while !Task.isCancelled {
				await jobs.refresh()
				await refresh()
				do { try await Task.sleep(for: .seconds(5)) } catch { break }
			}
		}
		.alert(
			"Run on \(name)?", isPresented: Binding(get: { model.pending != nil }, set: { if !$0 { model.pending = nil } }),
			presenting: model.pending
		) { item in
			Button("Run \(item.name)", role: .destructive) {
				Task { await model.run(item, client: client, jobs: jobs) }
			}
			Button("Cancel", role: .cancel) {}
		} message: {
			Text($0.operation?.impact ?? "")
		}
		.alert(
			"Cancel queued command on \(name)?",
			isPresented: Binding(get: { model.cancelling != nil }, set: { if !$0 { model.cancelling = nil } }),
			presenting: model.cancelling
		) { item in
			Button("Cancel Command", role: .destructive) {
				Task { await model.cancel(item, client: client) }
			}
			Button("Keep", role: .cancel) {}
		} message: {
			Text($0.name)
		}
		.safeAreaInset(edge: .bottom) { JobBanner(jobs: jobs) }
	}
	private func refresh() async { await model.refresh(client) }
	private func outcome(_ item: ScheduledJob) -> String {
		let known = Array(jobs.jobs.values) + (model.commands.value ?? [])
		let last = known.filter { $0.name == item.taskName && !$0.pending }.max { $0.id < $1.id }
		return last?.status.capitalized ?? "Unknown"
	}
	private func time(_ value: String?) -> String {
		guard let value, !value.hasPrefix("0001-") else { return "Never" }
		return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value).formatted())
			?? value
	}
}
