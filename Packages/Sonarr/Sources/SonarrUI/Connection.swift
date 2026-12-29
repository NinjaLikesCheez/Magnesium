import Common
import Foundation
import Security
import SonarrAPI
import SwiftUI

#if os(iOS)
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
		case .unsupported: subtitle = "Requires Sonarr 4 or a preview server with a compatible v3 library."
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
		#if os(iOS)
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
			let previous = try? vault.load()
			if forget { try vault.forget() } else { try vault.save(draft) }
			if forget || previous?.address != draft.address { UserDefaults.standard.removeObject(forKey: Jobs.key(vault.id)) }
			return true
		} catch { problem = Problem(error); return false }
	}
}

struct ConnectionForm: View {
	@State private var editor: Editor
	@State private var attempt: UUID?
	@State private var confirming = false
	let name: String
	let jobs: Jobs?
	let changed: () -> Void
	init(vault: Vault, name: String, jobs: Jobs? = nil, changed: @escaping () -> Void) {
		_editor = State(initialValue: Editor(vault: vault))
		self.name = name
		self.jobs = jobs
		self.changed = changed
	}
	var body: some View {
		Form {
			if !editor.locked {
				if editor.saved {
					Section {
						NavigationLink("Customize Tabs") { TabEditor(id: editor.vault.id) }
						if let saved = try? editor.vault.load(), let client = try? saved.client() {
							if let jobs {
								NavigationLink("Quality Sizes") { QualitySizes(client: client, jobs: jobs, server: name) }
								NavigationLink("Diagnostics") { LogsView(client: client, jobs: jobs, server: name) }
								NavigationLink("Backups") { BackupsView(client: client, jobs: jobs, server: name, changed: changed) }
								NavigationLink("Updates and Power") { LifecycleView(client: client, jobs: jobs, server: name) }
								NavigationLink("Tasks") { TaskCenterView(client: client, jobs: jobs, name: name) }
								NavigationLink("Server Status") { ServerOverview(client: client, jobs: jobs) }
							}
							NavigationLink("Rotate Server API Key") { RotateKey(saved: saved, vault: editor.vault, changed: changed) }
							NavigationLink("General and Security") {
								ServerPreferences(client: client, server: name, section: .host).navigationTitle("General")
							}
							NavigationLink("Tags") { CatalogView(client: client, kind: .tags, server: name) }
							NavigationLink("Quality Profiles") { CatalogView(client: client, kind: .profiles, server: name) }
							NavigationLink("Custom Formats") { CatalogView(client: client, kind: .formats, server: name) }
							NavigationLink("Automatic Tagging") { CatalogView(client: client, kind: .rules, server: name) }
							NavigationLink("Release Profiles") { ReleasePolicies(client: client, server: name) }
							NavigationLink("Delay Profiles") { DelayProfiles(client: client, server: name) }
							if let jobs { NavigationLink("Providers") { ProviderSettings(client: client, server: name, jobs: jobs) } }
							NavigationLink("Remote Paths") { RemotePaths(client: client, server: name) }
							NavigationLink("Root Folders") { RootFoldersView(client: client) }
							NavigationLink("Media Management") {
								ServerPreferences(client: client, server: name, section: .media).navigationTitle("Media Management")
							}
							NavigationLink("Naming") {
								ServerPreferences(client: client, server: name, section: .naming).navigationTitle("Naming")
							}
							NavigationLink("Web Display") {
								ServerPreferences(client: client, server: name, section: .ui).navigationTitle("Web Display")
							}
						}
					}
				}
				Section {
					VStack(alignment: .leading, spacing: 8) {
						Image("SonarrLogo", bundle: .module).resizable().scaledToFit().frame(width: 54, height: 54)
							.accessibilityHidden(true)
						Text(editor.saved ? "Connection settings" : "Connect to Sonarr")
							.font(.title2.bold()).accessibilityAddTraits(.isHeader)
						Text("Find your API key in Sonarr under Settings → General → Security.")
							.foregroundStyle(.secondary)
					}.padding(.vertical, 6)
				}.listRowBackground(Color.clear)
				Section {
					VStack(alignment: .leading, spacing: 6) {
						Text("Server URL").font(.subheadline.weight(.medium))
						TextField("Address including base path", text: $editor.draft.address)
							.accessibilityLabel("Server URL")
							.autocorrectionDisabled()
							#if os(iOS) || os(visionOS)
								.textInputAutocapitalization(.never).keyboardType(.URL)
							#endif
					}
					VStack(alignment: .leading, spacing: 6) {
						Text("API key").font(.subheadline.weight(.medium))
						SecureField("Enter API key", text: $editor.draft.secret).accessibilityLabel("API key")
					}
				} footer: {
					Text("Include the reverse proxy path. Use HTTPS to protect your key.")
				}
				Section {
					if let server = editor.verified {
						Label(server, systemImage: "checkmark.circle.fill")
						Button("Save Connection") { if editor.commit() { changed() } }
					} else if editor.token != nil {
						ProgressView("Testing connection")
					} else {
						Button("Test Connection", systemImage: "network") { attempt = UUID() }
							.disabled(editor.draft.address.isEmpty || editor.draft.secret.isEmpty)
					}
				}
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
