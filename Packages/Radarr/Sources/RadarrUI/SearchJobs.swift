import Common
import CommonUI
import RadarrAPI
import SwiftUI

extension CommandJob {
	var cancellationScope: String {
		movies.isEmpty ? request.scopeTitle : "\(request.scopeTitle): \(movies.joined(separator: ", "))"
	}

	var statusText: String {
		switch state {
		case .submitting: "Submitting…"
		case .rejected: "Search rejected"
		case .submissionUncertain: "Submission unconfirmed. Check Radarr before searching again."
		case .queued: cancellationAttempted ? "Last reported queued. Cancellation not confirmed." : "Queued"
		case .running: "Running"
		case .cancelling: "Requesting cancellation…"
		case .cancellationUncertain: "Cancellation unconfirmed. Radarr may still run this search."
		case .unavailable: "Status unavailable. Checking again automatically."
		case .vanished: "Radarr no longer reports this search. Its outcome is unknown."
		case .completed: "Search complete. There may be no download. Check Queue for activity."
		case .failed: "Search failed"
		case .cancelled:
			removedFromQueueOnly ? "Removed from the queue. Radarr may run this search after a restart." : "Cancelled on Radarr"
		}
	}
}

struct SearchJobsButton: View {
	@Environment(\.radarrName) private var name
	@State private var showing = false
	let commands: CommandJobs
	var label: String?

	var body: some View {
		if !commands.searchJobs.isEmpty {
			Button(label ?? "Automatic searches (\(commands.searchJobs.count))", systemImage: "list.bullet.clipboard") {
				showing = true
			}
			.sheet(isPresented: $showing) {
				NavigationStack {
					List {
						Section {
							Text(name).font(.headline).privacySensitive()
						} footer: {
							Text("Closing this view or dismissing a status does not stop a search on Radarr.")
						}
						ForEach(commands.searchJobs.sorted { $0.id.uuidString < $1.id.uuidString }) { job in
							SearchJobSection(job: job, commands: commands, name: name)
						}
					}
					.navigationTitle("Automatic Searches")
					.toolbar { Button("Done") { showing = false } }
				}
			}
		}
	}
}

private struct SearchJobSection: View {
	let job: CommandJob
	let commands: CommandJobs
	let name: String
	@State private var confirming = false

	var body: some View {
		Section(job.request.scopeTitle) {
			if !job.movies.isEmpty { Text(job.movies.joined(separator: ", ")).privacySensitive() }
			if let command = job.command { Text("Command #\(command.id)").font(.caption) }
			if let problem = Problem(job: job) {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Dismiss Status") { commands.dismiss(job) }
			} else {
				Text(job.statusText)
				if job.canDismiss { Button("Dismiss Status") { commands.dismiss(job) } }
			}
			if job.canCheckStatus {
				Button("Check Status") { Task { await commands.reconcile(job) } }
			}
			if job.canCancel {
				Button("Cancel on Radarr", role: .destructive) { confirming = true }
					.confirmationDialog("Cancel queued search?", isPresented: $confirming, titleVisibility: .visible) {
						Button("Cancel Queued Search", role: .destructive) { Task { await commands.cancel(job) } }
						Button("Keep Search", role: .cancel) {}
					} message: {
						Text("\(name) · \(job.cancellationScope). Radarr can only cancel this search before it starts.")
							.privacySensitive()
					}
			}
		}
	}

	private struct Problem: VisualError {
		let title: String
		let subtitle: String
		let systemName = "exclamationmark.triangle"

		init?(job: CommandJob) {
			title = job.statusText
			switch job.state {
			case .failed: subtitle = "Check Radarr before starting another search."
			case .rejected(.unauthorized), .rejected(.invalidKey): subtitle = ConnectionForm.Model.Problem.key.subtitle
			case .rejected: subtitle = "Check that the server supports this search."
			default: return nil
			}
		}
	}
}
