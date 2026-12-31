import Common
import CommonUI
import RadarrAPI
import SwiftUI

struct ScanStatus: View {
	let job: CommandJob
	let commands: CommandJobs

	var body: some View {
		if case .manualImport(let review) = job.request {
			Section("Manual Import") {
				if let problem = Problem(job: job) {
					ErrorPanelCard(error: problem, primaryButtonTitle: "Dismiss Status") { commands.dismiss(job) }
				} else {
					Text(manualStatus)
				}
				if job.needsObservation || job.state == .vanished {
					Button("Check Status") { Task { await commands.reconcile(job) } }
				}
				if job.canDismiss {
					let result = commands.outcomes[job.id]
					ForEach(review.files) { file in
						VStack(alignment: .leading) {
							Text(verbatim: file.path).privacySensitive()
							switch result?.files[file.movieId] {
							case .newMatchingSize:
								Text("Movie #\(file.movieId): New file of matching size")
							case .missingPrevious:
								Label("Movie #\(file.movieId): Previous file missing. Radarr lists no replacement.",
									systemImage: "exclamationmark.triangle")
							case .previousPresent:
								Text("Movie #\(file.movieId): Previous file still listed")
							case .readFailed:
								Text("Movie #\(file.movieId): Could not check files")
							case .unresolved, nil:
								Text("Movie #\(file.movieId): Unresolved")
							}
						}
					}
					if let count = result?.queueCount {
						Text("Matching queue entries: \(count)")
					} else { Text("Queue status unknown") }
					Button("Check Files and Queue") { Task { await commands.checkImport(job) } }
					Text("Check History before importing again. Dismissing does not stop Radarr.")
					if Problem(job: job) == nil { Button("Dismiss Status") { commands.dismiss(job) } }
				}
			}
			.task(id: job) { await commands.checkImport(job) }
		} else {
			scanSection
		}
	}

	private var manualStatus: String {
		switch job.state {
		case .completed: "Command finished. Check individual files below."
		case .submissionUncertain, .vanished, .cancellationUncertain: "Import outcome unknown."
		default: job.statusText
		}
	}

	private var scanSection: some View {
		Section("Import Scan") {
			if let scan = job.request.scan { Text(verbatim: scan.path).privacySensitive() }
			if let command = job.command { Text("Command #\(command.id)").font(.caption) }
			if let problem = Problem(job: job) {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Dismiss Status") { commands.dismiss(job) }
			} else {
				Text(status)
				if job.canDismiss { Button("Dismiss Status") { commands.dismiss(job) } }
			}
			if job.needsObservation || job.state == .vanished {
				Button("Check Status") { Task { await commands.reconcile(job) } }
			}
		}
	}

	private var status: String {
		switch job.state {
		case .completed: "Scan finished. Check Queue and History to see which files were imported."
		case .submissionUncertain, .vanished: "Outcome unknown. Check Queue and History before scanning again."
		case .cancellationUncertain: "Cancellation unconfirmed. The scan may still run."
		default: job.statusText
		}
	}

	private struct Problem: VisualError {
		let title: String
		let subtitle: String
		let systemName = "exclamationmark.triangle"

		init?(job: CommandJob) {
			let manual: Bool
			if case .manualImport = job.request { manual = true } else { manual = false }
			switch job.state {
			case .failed:
				title = manual ? "Import failed" : "Scan unsuccessful"
				subtitle = manual ? "Some files may have changed." : "Check Queue and History before scanning again."
			case .rejected(let error):
				title = manual ? "Import rejected" : "Scan rejected"
				subtitle = ConnectionForm.Model.Problem(error).subtitle
			default: return nil
			}
		}
	}
}
