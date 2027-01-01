import SwiftUI
import TautulliAPI

struct StopSection: View {
	let stream: LiveStream
	let client: TautulliClient
	let name: String
	let current: () -> Bool
	@Environment(\.scenePhase) private var phase
	@State private var enabled = false
	@State private var message = ""
	@State private var confirming = false
	@State private var action = StreamStop()
	@State private var visible = false

	var body: some View {
		Section("Playback controls") {
			if let outcome = action.outcome {
				Text(status(outcome))
				if let playing = action.stillPlaying {
					Text(playing ? "Still listed in activity." : "No longer listed in activity.")
				} else if outcome != .notSent && outcome != .ended {
					Text("Activity could not be refreshed.")
				}
			} else if action.started {
				ProgressView("Checking playback and requesting stop")
			} else {
				Toggle("Allow stopping this stream", isOn: $enabled)
				if enabled {
					TextField("Message to viewer (optional)", text: $message, axis: .vertical)
					Button("Review Stop Request", role: .destructive) { confirming = true }
				}
			}
		}
		.onAppear { visible = true }
		.onDisappear {
			visible = false; enabled = false; confirming = false
		}
		.onChange(of: phase) { _, value in
			if value != .active { enabled = false; confirming = false }
		}
		.confirmationDialog("Stop playback?", isPresented: $confirming, titleVisibility: .visible) {
			Button("Stop Playback", role: .destructive) {
				Task { @MainActor in
					await action.submit(stream, message: message, client: client) {
						enabled && visible && phase == .active && current()
					}
				}
			}
			Button("Cancel", role: .cancel) {}
		} message: {
			Text(
				"""
				Server: \(name)
				Viewer: \(stream.viewer)
				Title: \(stream.title)
				Player: \(stream.player)
				Reason: \(message.isEmpty ? "Server default" : message)
				""")
		}
	}

	private func status(_ outcome: StreamStop.Outcome) -> String {
		switch outcome {
		case .accepted: "Stop request accepted."
		case .rejected: "The server rejected the stop request."
		case .ended: "Playback ended or changed. No request sent."
		case .notSent: "Playback could not be verified. No request sent."
		case .unknown: "Outcome unknown. Check activity before taking further action."
		}
	}
}
