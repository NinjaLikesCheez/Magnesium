import Common
import Foundation
import Security
import SonarrAPI
import SwiftUI

#if os(iOS) || os(visionOS)
	import CommonUI
#endif

struct Credentials: Codable, Equatable, Sendable {
	var address = ""
	var secret = ""
	func client() throws -> Client { try Client(address: address, key: { secret }) }
}

// One Keychain update commits the endpoint and key together, even across a process exit.
@MainActor struct Vault {
	let id: UUID
	let store: any Keychain
	private var query: KeychainQuery {
		KeychainQuery(class: kSecClassGenericPassword as String, service: "Magnesium.Sonarr", account: id.uuidString)
	}
	func load() throws -> Credentials? {
		guard let data = try store.data(for: query) else { return nil }
		return try JSONDecoder().decode(Credentials.self, from: data)
	}
	func save(_ credentials: Credentials) throws {
		try store.set(JSONEncoder().encode(credentials), for: query)
	}
	func forget() throws { try store.removeData(for: query) }
}

struct Problem: VisualError {
	var title: String { "Sonarr" }
	var systemName: String { "exclamationmark.triangle" }
	let subtitle: String
	init(_ error: Error) {
		switch error as? Failure {
		case .address: subtitle = "Use an HTTP or HTTPS address without credentials or query parameters."
		case .key: subtitle = "Check your API key in connection settings."
		case .path: subtitle = "Check the URL base path."
		case .login: subtitle = "The proxy returned a sign-in page."
		case .redirect: subtitle = "Use the final server address. Redirects are blocked."
		case .unsupported: subtitle = "This connection requires Sonarr 4."
		case .tls: subtitle = "Check the server certificate."
		case .offline: subtitle = "Could not reach the server."
		case .timeout: subtitle = "The request timed out."
		case nil: subtitle = "Could not access the saved connection. Unlock your device and retry."
		default: subtitle = "Unexpected server response."
		}
	}
}

struct ProblemView: View {
	let problem: Problem
	let retry: () -> Void
	var body: some View {
		#if os(iOS) || os(visionOS)
			ErrorPanelCard(error: problem, primaryButtonTitle: "Retry", primaryButtonAction: retry)
		#else
			Text(problem.subtitle)
			Button("Retry", action: retry)
		#endif
	}
}

@Observable @MainActor final class Editor {
	let vault: Vault
	var draft = Credentials() {
		didSet { token = nil; verified = nil; problem = nil }
	}
	var verified: String?
	var problem: Problem?
	var saved = false
	var locked = false
	var token: UUID?
	init(vault: Vault) { self.vault = vault }
	func restore() {
		do {
			let current = try vault.load()
			draft = current ?? Credentials()
			saved = current != nil
			locked = false
		} catch { locked = true; problem = Problem(error) }
	}
	func test(probe: (Credentials) async throws -> Status = { try await $0.client().probe() }) async {
		let attempt = UUID()
		token = attempt
		problem = nil
		verified = nil
		defer { if token == attempt { token = nil } }
		do {
			let status = try await probe(draft)
			guard token == attempt, !Task.isCancelled else { return }
			verified = "\(status.instanceName ?? status.appName) · \(status.version)"
		} catch {
			guard token == attempt, !Task.isCancelled, !(error is CancellationError) else { return }
			problem = Problem(error)
		}
	}
	func commit(forget: Bool = false) -> Bool {
		guard !locked, forget || verified != nil else { return false }
		do {
			if forget { try vault.forget() } else { try vault.save(draft) }
			return true
		} catch { problem = Problem(error); return false }
	}
}

struct ConnectionForm: View {
	@State private var editor: Editor
	@State private var attempt: UUID?
	@State private var confirming = false
	let name: String
	let changed: () -> Void
	init(vault: Vault, name: String, changed: @escaping () -> Void) {
		_editor = State(initialValue: Editor(vault: vault))
		self.name = name
		self.changed = changed
	}
	var body: some View {
		Form {
			if !editor.locked {
				Section {
					TextField("Server URL including base path", text: $editor.draft.address)
						.autocorrectionDisabled()
						#if os(iOS) || os(visionOS)
							.textInputAutocapitalization(.never).keyboardType(.URL)
						#endif
					SecureField("API key", text: $editor.draft.secret)
				} footer: {
					Text("Include the reverse proxy path. Use HTTPS to protect your key.")
				}
				Button("Test Connection") { attempt = UUID() }.disabled(editor.token != nil)
				if editor.token != nil { ProgressView("Testing") }
				if let server = editor.verified { Text(server) }
				Button("Save") { if editor.commit() { changed() } }.disabled(editor.verified == nil)
				if editor.saved {
					Button("Forget Connection", role: .destructive) { confirming = true }
						.confirmationDialog("Forget \(name)?", isPresented: $confirming, titleVisibility: .visible) {
							Button("Forget", role: .destructive) { if editor.commit(forget: true) { changed() } }
						} message: {
							Text("Deletes the local URL and key but keeps this integration. Nothing changes on Sonarr.")
						}
				}
			}
			if let issue = editor.problem {
				ProblemView(problem: issue) { if editor.locked { editor.restore() } else { attempt = UUID() } }
			}
		}
		.navigationTitle(name)
		.onAppear { editor.restore() }
		.task(id: attempt) { if attempt != nil { await editor.test() } }
	}
}
