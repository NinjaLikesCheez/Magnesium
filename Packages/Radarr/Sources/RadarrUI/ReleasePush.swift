import CommonUI
import RadarrAPI
import SwiftUI

struct ReleasePush: View {
	@Environment(\.radarrInstallationName) private var name
	@State private var model: Model
	@State private var pending: Confirmation?
	@State private var previewRequest: UUID?

	init(session: RadarrSession, movie: MovieSummary) {
		_model = State(initialValue: Model(session: session, movie: movie))
	}

	var body: some View {
		Form {
			if !model.current {
				Text("Connection changed. Reopen this movie to continue.")
			} else if let attempt = model.attempt {
				activity(attempt)
			} else {
				preview
				if let problem = model.problem {
					ErrorPanelCard(error: problem, primaryButtonTitle: "Dismiss") { model.problem = nil }
				}
				if model.preview != nil && model.blocker == nil { fields }
			}
		}
		.navigationTitle("External Release")
		.privacySensitive()
		.task(id: previewRequest) {
			guard previewRequest != nil else { return }
			await model.parse()
			if !Task.isCancelled { previewRequest = nil }
		}
		.confirmationDialog(
			"Submit to \(name)?", isPresented: Binding(
				get: { pending != nil }, set: { if !$0 { pending = nil } }),
			titleVisibility: .visible, presenting: pending
		) { selection in
			Button("Submit release") { Task { await model.submit(selection) } }
			Button("Cancel", role: .cancel) {}
		} message: { selection in
			Text("""
				Movie: \(selection.movie)
				Release: \(selection.title)
				\(selection.kind.rawValue.capitalized) · \(selection.quality) · \(selection.published.formatted())
				Radarr logs the link, matches the title again and may start a download using its automatic rules.
				""")
		}
	}

	private var preview: some View {
		@Bindable var model = model
		return Section {
			LabeledContent("Movie", value: model.movie.reviewTitle)
			TextField("Release title", text: $model.title)
				.autocorrectionDisabled()
			if model.loading {
				ProgressView("Checking title…")
			} else {
				Button(model.preview == nil ? "Preview match" : "Check again") { previewRequest = UUID() }
					.disabled(!model.canParse)
			}
			if let result = model.preview {
				LabeledContent("Radarr match", value: result.movie?.reviewTitle ?? "No match")
				LabeledContent("Quality", value: result.quality ?? "Unknown")
				if let blocker = model.blocker { Label(blocker, systemImage: "exclamationmark.triangle") }
			}
		} header: {
			Text(name)
		} footer: {
			Text("Preview sends only the release title to Radarr. Enter a name, not a link. No download starts.")
		}
	}

	private var fields: some View {
		@Bindable var model = model
		return Section {
			Picker("Protocol", selection: $model.kind) {
				Text("Torrent").tag(ExternalRelease.Kind.torrent)
				Text("Usenet").tag(ExternalRelease.Kind.usenet)
			}
			#if !os(tvOS)
				DatePicker("Published", selection: $model.published, in: ...Date.now)
			#else
				LabeledContent("Published", value: model.published.formatted())
			#endif
			SecureField(model.kind == .torrent ? "Download URL or magnet" : "Download URL", text: $model.link)
				.autocorrectionDisabled()
				.accessibilityLabel(model.kind == .torrent ? "Download URL or magnet" : "Download URL")
				#if os(iOS) || os(visionOS)
					.textInputAutocapitalization(.never)
					.keyboardType(.URL)
				#endif
			if !model.link.isEmpty && model.release == nil {
				Text("Use an HTTP or HTTPS link without credentials or fragments, or a single BTIH magnet for torrents.")
			}
			Button("Review release…") { pending = model.confirmation }
				.disabled(model.confirmation == nil)
		} header: {
			Text("Release details")
		} footer: {
			Text("Use a trusted source. Radarr logs the full link. Don’t include secrets. Magnesium won’t open the link.")
		}
	}

	private func activity(_ attempt: Attempt) -> some View {
		Section("Request on \(name)") {
			Text(attempt.selection.movie)
			Text(attempt.selection.title)
			switch attempt.state {
			case .sending: ProgressView("Submitting release…")
			case .approved: Label("Radarr approved the release", systemImage: "checkmark.circle")
			case .delayed: Label("Radarr temporarily rejected the release", systemImage: "clock")
			case .uncertain: Label("Submission not confirmed", systemImage: "exclamationmark.triangle")
			}
			if attempt.checking {
				ProgressView("Checking activity…")
			} else if attempt.state != .sending {
				LabeledContent("Queue", value: evidence(attempt.queueMatch))
				LabeledContent("Movie history", value: evidence(attempt.historyMatch))
				Button("Check queue and history again") { Task { await model.checkActivity() } }
			}
			Text("Activity may appear later or belong to another request. This link won’t be submitted again.")
		}
	}

	private func evidence(_ match: Bool?) -> String {
		guard let match else { return "Unavailable" }
		return match ? "Similar activity" : "Not on first page"
	}
}
