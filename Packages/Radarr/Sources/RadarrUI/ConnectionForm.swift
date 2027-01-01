import Common
import CommonUI
import RadarrAPI
import SwiftUI

struct ConnectionForm: View {
	#if DEBUG
		@Environment(\.radarrScreen) private var screen
	#endif
	@State private var model: Model
	@State private var confirming = false
	let name: String
	let changed: () -> Void

	init(session: RadarrSession, name: String, changed: @escaping () -> Void = {}) {
		_model = State(initialValue: Model(session: session))
		self.name = name
		self.changed = changed
	}

	var body: some View {
		Form {
			if model.session.locked {
				ErrorPanelCard(error: Model.Problem.storage, primaryButtonTitle: "Retry") {
					model.session.restore()
					model = Model(session: model.session)
				}
			} else if model.session.malformed {
				ErrorPanelCard(error: Model.Problem.malformed, primaryButtonTitle: "Reset Local Connection") {
					confirming = true
				}
			} else {
				Section {
					VStack(alignment: .leading, spacing: 8) {
						Image("RadarrLogo", bundle: .module).resizable().scaledToFit().frame(width: 54, height: 54)
							.accessibilityHidden(true)
						Text(model.session.isConfigured ? "Connection settings" : "Connect to Radarr")
							.font(.title2.bold()).accessibilityAddTraits(.isHeader)
						Text("Find your API key in Radarr under Settings → General → Security.")
							.foregroundStyle(.secondary)
					}.padding(.vertical, 6)
				}.listRowBackground(Color.clear)
				if model.session.isConfigured {
					NavigationLink("Administration") {
						RadarrAdministration(session: model.session, name: name).id(model.session.generation)
					}
					.disabled(model.attempt != nil || !canReuse || !model.secret.isEmpty)
					NavigationLink("Quality Sizes") {
						QualitySizes(session: model.session, name: name).id(model.session.generation)
					}
					.disabled(model.attempt != nil || !canReuse || !model.secret.isEmpty)
					NavigationLink("Custom Formats") {
						CustomFormats(session: model.session, name: name).id(model.session.generation)
					}
					.disabled(model.attempt != nil || !canReuse || !model.secret.isEmpty)
					NavigationLink("Diagnostics") {
						Diagnostics(session: model.session, name: name).id(model.session.generation)
					}
					.disabled(model.attempt != nil || !canReuse || !model.secret.isEmpty)
				}
				fields
				actions
			}
			#if !os(iOS)
				if let problem = model.problem { errorCard(problem) }
			#endif
		}
		.navigationTitle(name)
		#if DEBUG
			.onAppear { screen(.setup(model)) }
		#endif
		.confirmationDialog("Forget \(name)?", isPresented: $confirming, titleVisibility: .visible) {
			Button("Forget", role: .destructive) { if model.forget() { changed() } }
		} message: {
			Text("Deletes the local address and API key but keeps this integration. Nothing changes on Radarr.")
		}
		.task(id: model.attempt) { [model, token = model.attempt] in
			if let token { await model.test(token) }
		}
		.onChange(of: model.session.generation) { model = Model(session: model.session) }
		.onDisappear { model.invalidate() }
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
	}

	private func errorCard(_ problem: Model.Problem) -> some View {
		ErrorPanelCard(error: problem) { model.problem = nil }
	}

	private var fields: some View {
		Section {
			VStack(alignment: .leading, spacing: 6) {
				Text("Server URL").font(.subheadline.weight(.medium))
				TextField("Address including base path", text: $model.address)
					.accessibilityLabel("Server URL")
					.autocorrectionDisabled()
					#if os(iOS) || os(visionOS)
						.textInputAutocapitalization(.never).keyboardType(.URL)
					#endif
			}
			VStack(alignment: .leading, spacing: 6) {
				Text("API key").font(.subheadline.weight(.medium))
				SecureField(canReuse ? "Leave blank to keep saved key" : "Enter API key", text: $model.secret)
					.accessibilityLabel("API key")
			}
		} footer: {
			Text("Include any reverse proxy path. Use HTTPS. HTTP sends your API key and movie data without encryption.")
		}
		.disabled(model.attempt != nil)
	}

	private var canReuse: Bool { model.session.isConfigured && model.address == model.session.address }

	@ViewBuilder private var actions: some View {
		Section {
			if let version = model.version {
				Label("Radarr \(version)", systemImage: "checkmark.circle.fill")
				Button("Save Connection") { if model.save() { changed() } }
			} else if model.attempt != nil {
				ProgressView("Testing connection")
				Button("Cancel", role: .cancel) { model.invalidate() }
			} else {
				Button("Test Connection", systemImage: "network") { model.beginTest() }
					.disabled(model.address.isEmpty || (!canReuse && model.secret.isEmpty))
			}
		}
		if model.session.isConfigured {
			Button("Forget Connection", role: .destructive) { confirming = true }
		}
	}
}

extension ConnectionForm.Model {
	enum Problem: VisualError, Identifiable {
		case address, key, storage, malformed, login, redirect, offline, response, service, unsupported
		var id: Self { self }
		var title: String { "Radarr Connection" }
		var systemName: String { "exclamationmark.triangle" }
		var subtitle: String {
			switch self {
			case .address: "Use an HTTP or HTTPS address without credentials or query parameters."
			case .key: "Check the API key. Enter it again if you changed the server address."
			case .storage: "Could not access Keychain. Unlock your device and try again."
			case .malformed: "The saved connection is damaged. Reset it on this device to enter the address and key again."
			case .login: "The server returned a sign-in page. Check the proxy settings."
			case .redirect: "Use the final server address. Redirects are blocked."
			case .offline: "Could not reach the server. Check your connection and try again."
			case .response: "Unexpected response. Check the server address and base path."
			case .service: "This server is not Radarr. Check the address and base path."
			case .unsupported: "Check the server version. This integration supports Radarr 6 and 7."
			}
		}

		init(_ error: any Error) {
			switch error as? RadarrError {
			case .invalidURL: self = .address
			case .invalidKey, .unauthorized: self = .key
			case .login: self = .login
			case .redirect: self = .redirect
			case .transport: self = .offline
			default: self = .response
			}
		}
	}
}
