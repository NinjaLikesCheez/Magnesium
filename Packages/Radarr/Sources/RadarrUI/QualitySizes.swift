import CommonUI
import RadarrAPI
import SwiftUI

struct QualitySizes: View {
	let session: RadarrSession
	let name: String
	private let model: Model
	@State private var confirmation: UUID?
	@State private var minutes = 120

	init(session: RadarrSession, name: String) {
		self.session = session
		self.name = name
		model = session.qualitySizes
	}

	var body: some View {
		Form {
			Section {
				Text(name).font(.headline).privacySensitive()
				if model.busy { ProgressView("Checking Radarr…") }
				if let problem = model.problem ?? (model.stale && model.job == nil ? .changed : nil) {
					ErrorPanelCard(error: problem, primaryButtonTitle: model.dirty ? "Discard Edits and Reload" : "Reload") {
						Task { await model.refresh() }
					}
					if problem == .uncertain { Button("Dismiss Save Status") { model.acknowledge() } }
				}
				if let job = model.job { resetStatus(job) }
			}.disabled(model.busy)
			if let snapshot = model.snapshot {
				if snapshot.rows.isEmpty {
					Text("No quality definitions")
				} else {
					controls(snapshot.limits)
					let review = model.review
					ForEach(snapshot.rows) { row in
						SizeEditor(row: row, limits: snapshot.limits, minutes: minutes,
							draft: model.draftBinding(for: row, review: review))
							.disabled(!model.editable)
					}
				}
			}
		}
		.navigationTitle("Quality Sizes")
		#if os(iOS)
			.toolbar(.hidden, for: .tabBar)
		#endif
		.toolbar {
			Button("Save") { Task { await model.save() } }.disabled(!model.canSave)
		}
		.task(id: model.job?.canDismiss) {
			await model.refreshVisible()
		}
		.radarrUpdates(
			session, .qualitySizes, busy: { model.busy || confirmation != nil },
			refresh: { await model.refreshVisible() })
	}

	static let unlimitedPreferred = "Unlimited (prefer larger)"

	static func preferredExample(_ value: Double?, minutes: Int) -> String {
		example(value, minutes: minutes, fallback: unlimitedPreferred)
	}

	fileprivate static func example(_ value: Double?, minutes: Int, fallback: String) -> String {
		guard let value else { return fallback }
		return (value * Double(minutes)).formatted(.number.precision(.fractionLength(0...3))) + " MB"
	}

	private func controls(_ limits: QualitySizesSnapshot.Limits) -> some View {
		Section {
			Picker("Example runtime", selection: $minutes) {
				ForEach([90, 120, 150, 180], id: \.self) { Text("\($0) minutes").tag($0) }
			}
			if model.dirty {
				Button("Discard Edits") { Task { await model.refresh() } }.disabled(model.busy)
			} else {
				Button("Reset All Sizes…", role: .destructive) { confirmation = model.review }
					.disabled(!model.canReset)
					.confirmationDialog(
						"Reset all quality sizes on \(name)?",
						isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
						titleVisibility: .visible, presenting: confirmation
					) { review in
						Button("Reset All Sizes", role: .destructive) { Task { await model.reset(review: review) } }
					} message: { _ in
						Text("Radarr will replace every quality’s size limits with its current defaults. Titles stay unchanged.")
					}
			}
		} footer: {
			Text("Enter \(limits.min)–\(limits.max) MB/min. Clear the maximum for unlimited size.")
			Text("Changes affect release selection.")
		}
	}

	@ViewBuilder private func resetStatus(_ job: CommandJob) -> some View {
		Text("Reset all sizes").font(.headline)
		switch job.state {
		case .queued, .running, .submitting, .unavailable: Text(job.statusText)
		case .completed: Text("Reset complete. Review the sizes reported by Radarr.")
		case .failed, .rejected, .cancelled: Text("Reset did not complete. Check the current sizes.")
		default: Text("Reset outcome unknown. Dismissing this status won’t stop Radarr.")
		}
		if job.needsObservation || job.state == .vanished {
			Button("Check Status") { Task { await session.commands.reconcile(job) } }
		}
		if job.canDismiss { Button("Dismiss Status") { session.commands.dismiss(job) } }
	}
}

extension QualitySizes.Model {
	func draftBinding(for row: QualityDefinition, review: UUID) -> Binding<QualitySizes.Draft> {
		Binding(get: { self.drafts[row.id] ?? QualitySizes.Draft(row) }, set: { draft in
			guard self.review == review, self.editable else { return }
			self.drafts[row.id] = draft
		})
	}
}

private struct SizeEditor: View {
	let row: QualityDefinition
	let limits: QualitySizesSnapshot.Limits
	let minutes: Int
	@Binding var draft: QualitySizes.Draft

	var body: some View {
		Section {
			field("Minimum", $draft.minimum, empty: "No minimum")
			field("Preferred", $draft.preferred, empty: QualitySizes.unlimitedPreferred)
			field("Maximum", $draft.maximum, empty: "Unlimited")
			if let updated = try? draft.applying(to: row), limits.allows(updated) {
				let minimum = QualitySizes.example(updated.minSize, minutes: minutes, fallback: "No minimum")
				let preferred = QualitySizes.preferredExample(updated.preferredSize, minutes: minutes)
				let maximum = QualitySizes.example(
					updated.maxSize == 0 ? nil : updated.maxSize, minutes: minutes, fallback: "Unlimited")
				Text("\(minutes) min: \(minimum) · \(preferred) · \(maximum)")
					.font(.footnote).foregroundStyle(.secondary)
			} else {
				Label("Use values within range, in ascending order. Clear zero maximums.", systemImage: "exclamationmark.triangle")
					.font(.footnote)
			}
		} header: { Text(row.title).privacySensitive() }
	}

	private func field(_ label: String, _ text: Binding<String>, empty: String) -> some View {
		LabeledContent(label) {
			TextField(label, text: text, prompt: Text(empty)).multilineTextAlignment(.trailing)
				.accessibilityLabel("\(row.title), \(label), MB per minute")
				#if os(iOS)
					.keyboardType(.decimalPad)
				#endif
		}
	}
}
