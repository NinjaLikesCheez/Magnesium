import SonarrAPI
import SwiftUI

struct AccessGate: View {
	let library: Library
	let schedule: Schedule
	let name: String
	let menu: AnyView
	@AppStorage private var expected: String
	init(library: Library, schedule: Schedule, name: String, menu: AnyView) {
		self.library = library; self.schedule = schedule; self.name = name; self.menu = menu
		_expected = AppStorage(wrappedValue: "", RotateKey.key(library.installation))
	}
	var body: some View {
		if expected.isEmpty {
			SonarrTabs(library: library, schedule: schedule, name: name, menu: menu)
		} else {
			VStack {
				menu; Text("Refresh paused. Open Rotate Server API Key in settings to verify access.")
			}
		}
	}
}
struct RotateKey: View {
	let saved: Credentials
	let vault: Vault
	let changed: () -> Void
	@AppStorage private var expected: String
	@State private var review = false
	@State private var busy = false
	@State private var replacement = ""
	@State private var message = ""
	static func key(_ id: UUID) -> String { "Sonarr.rotation.\(id)" }
	init(saved: Credentials, vault: Vault, changed: @escaping () -> Void) {
		self.saved = saved; self.vault = vault; self.changed = changed
		_expected = AppStorage(wrappedValue: "", Self.key(vault.id))
	}
	var body: some View {
		Form {
			Section(saved.address) {
				Text("Reset affects every app. Edit Connection settings for local changes only.")
				Text("Check browser access first. Find the key in Sonarr: Settings → General → Security.")
				if expected.isEmpty {
					Button("Reset Server API Key", role: .destructive) { review = true }
				} else {
					Text("Reset outcome may be unknown. Refresh is paused until access to \(expected) is verified.")
					SecureField("Current server API key", text: $replacement)
					Button("Verify and Reconnect") { Task { await recover(replacement) } }.disabled(replacement.isEmpty)
					Button("Verify Previous Key") { Task { await recover(saved.secret) } }
				}
			}
			if busy { ProgressView() }
			if !message.isEmpty { Text(message) }
		}.disabled(busy).interactiveDismissDisabled(busy)
			.confirmationDialog(
				"Invalidate the API key on \(saved.address)?", isPresented: $review, titleVisibility: .visible
			) {
				Button("Invalidate Key for All Apps", role: .destructive) { Task { await rotate() } }
			}
	}
	private func rotate() async {
		guard !busy, expected.isEmpty else { return }
		busy = true; defer { busy = false }
		do {
			let client = try saved.client()
			let status = try await client.probe()
			expected = status.instanceName ?? status.appName
			guard !expected.isEmpty else { throw ConfigError.outdated }
			let job = try await client.submit(.resetServerKey)
			message = "Reset requested. Command \(job.id). Verify the key before resuming."
		} catch {
			message =
				expected.isEmpty
				? "Cannot verify server. No reset sent." : "Reset not confirmed. Verify access before continuing."
		}
	}
	private func recover(_ secret: String) async {
		guard !busy, !expected.isEmpty else { return }
		busy = true; defer { busy = false }
		do {
			let candidate = Credentials(address: saved.address, secret: secret)
			let status = try await candidate.client().probe()
			guard (status.instanceName ?? status.appName) == expected, try vault.load() == saved else {
				throw ConfigError.outdated
			}
			try vault.save(candidate)
			replacement = ""; expected = ""; changed()
		} catch { message = "Verification failed. The saved key was not changed." }
	}
}
