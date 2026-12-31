import Common
import CommonUI
import RadarrAPI
import SwiftUI

struct ScanStatus: View {
	let job: CommandJob
	let commands: CommandJobs

	var body: some View {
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
			switch job.state {
			case .failed:
				title = "Scan unsuccessful"
				subtitle = "Check Queue and History before scanning again."
			case .rejected(let error):
				title = "Scan rejected"
				subtitle = ConnectionForm.Model.Problem(error).subtitle
			default: return nil
			}
		}
	}
}
