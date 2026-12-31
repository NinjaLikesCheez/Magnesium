import CommonUI
import RadarrAPI
import SwiftUI

struct HostAdministration: View {
	private typealias Field = HostAdminSettings.Field
	@State private var model: Model
	@State private var confirmingSave = false
	@State private var confirmingReset = false
	@State private var repair = false
	let name: String

	init(session: RadarrSession, name: String) {
		_model = State(initialValue: Model(session: session))
		self.name = name
	}

	var body: some View {
		Form {
			Section {
				if model.busy { ProgressView("Contacting Radarr") }
				if let notice = model.notice { Text(notice) }
				if model.needsKey {
					Text("Check Settings → General → Security in Radarr. Update every client that used the old API key.")
				} else {
					Button(model.changes.isEmpty ? "Reload Settings" : "Discard Edits and Reload") {
						Task { await model.load() }
					}.disabled(!model.available)
				}
				Button("Repair Connection") { repair = true }
					.disabled(model.busy || model.session.adminWrite != nil || !model.current)
			} header: {
				Text(name)
			} footer: {
				Text("The saved connection stays unchanged until you test and save a replacement.")
			}
			#if !os(iOS)
				if let problem = model.problem { errorCard(problem) }
			#endif
			if let settings = model.settings, !model.needsKey {
				fields(settings)
				if !model.changes.isEmpty { review }
				Section {
					Button("Reset API Key…", role: .destructive) { confirmingReset = true }
						.disabled(!model.canRotate)
				} footer: {
					Text("Before resetting, make sure you can sign in to Radarr without the API key.")
				}
			}
		}
		.navigationTitle("Host Settings")
		.task { if model.settings == nil && model.notice == nil { await model.load() } }
		.sheet(isPresented: $repair) {
			NavigationStack {
				ConnectionForm(session: model.session, name: name) { repair = false }
					.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { repair = false } } }
			}
		}
		.confirmationDialog("Apply settings to \(name)?", isPresented: $confirmingSave, titleVisibility: .visible) {
			Button("Apply Settings", role: .destructive) { Task { await model.save() } }
		} message: { Text(warning) }
		.confirmationDialog("Reset the API key on \(name)?", isPresented: $confirmingReset, titleVisibility: .visible) {
			Button("Reset API Key", role: .destructive) { Task { await model.rotate() } }
		} message: {
			Text("All clients may disconnect immediately. Get the new key from Radarr and update each client.")
		}
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
	}

	private func errorCard(_ problem: Model.Problem) -> some View {
		ErrorPanelCard(error: problem) { model.problem = nil }
	}

	@ViewBuilder private func fields(_ settings: HostAdminSettings) -> some View {
		Group {
			Section("General") { rows([.instanceName, .launchBrowser, .analyticsEnabled], settings) }
			Section("Network and TLS") {
				rows([.bindAddress, .port, .urlBase, .allowedHosts, .enableSsl, .sslPort, .sslCertPath, .sslKeyPath], settings)
			}
			Section {
				rows([.authenticationMethod, .authenticationRequired, .trustedNetworks], settings)
			} header: { Text("Security") } footer: {
				Text("Manage passwords, external authentication and certificate credentials directly in Radarr.")
			}
			Section {
				rows([.proxyEnabled, .proxyType, .proxyHostname, .proxyPort,
					.proxyBypassFilter, .proxyBypassLocalAddresses], settings)
			} header: { Text("Outbound Proxy") } footer: {
				Text("Change a proxy that has saved credentials in Radarr. Its credentials cannot be moved here.")
			}
		}.disabled(!model.available || model.stale).privacySensitive()
	}

	private func rows(_ fields: [Field], _ settings: HostAdminSettings) -> some View {
		ForEach(fields, id: \.self) { field in
			if let original = settings[field] {
				let value = Binding(get: { model.edits[field] ?? original }, set: { model.edit(field, $0) })
				let options = settings.options(field)
				if field.toggle {
					Toggle(field.label, isOn: Binding(
						get: { value.wrappedValue == "true" }, set: { value.wrappedValue = String($0) }))
				} else if !options.isEmpty {
					Picker(field.label, selection: value) {
						if !options.contains(original) { Text(original).tag(original) }
						ForEach(options, id: \.self) { Text($0).tag($0) }
					}
				} else if field == .authenticationMethod {
					LabeledContent(field.label, value: original)
				} else {
					LabeledContent(field.label) {
						TextField(field.label, text: value).multilineTextAlignment(.trailing).autocorrectionDisabled()
							#if os(iOS) || os(visionOS)
								.textInputAutocapitalization(.never)
							#endif
					}
				}
			}
		}
	}

	private var warning: String {
		if model.changes.allSatisfy({ [.instanceName, .launchBrowser, .analyticsEnabled].contains($0) }) {
			return "This changes general preferences on the server for all users."
		}
		return "Network, TLS or sign-in changes may expose Radarr or lock out clients after restart. "
			+ "A proxy can see outbound traffic. Keep direct access and use Repair Connection if disconnected."
	}

	private var review: some View {
		Section {
			ForEach(model.changes, id: \.self) { field in
				let old = model.settings?[field] ?? ""
				let new = model.edits[field] ?? ""
				VStack(alignment: .leading) {
					Text(field.label).font(.headline)
					Text("From: \(old.isEmpty ? "Not set" : old)")
					Text("To: \(new.isEmpty ? "Not set" : new)")
				}.privacySensitive()
			}
			Text(warning)
			if !model.canSave && model.available && !model.stale {
				Text("Check addresses and ports. Change password-protected proxy or certificate destinations in Radarr.")
			}
			Button("Apply Settings…") { confirmingSave = true }.disabled(!model.canSave)
		} header: { Text("Review Changes") }
	}
}

extension HostAdminSettings.Field {
	fileprivate var label: String {
		switch self {
		case .instanceName: "Instance name"
		case .launchBrowser: "Launch browser on startup"
		case .analyticsEnabled: "Send analytics"
		case .bindAddress: "Bind address"
		case .port: "HTTP port"
		case .urlBase: "URL base"
		case .allowedHosts: "Allowed hosts"
		case .enableSsl: "Enable TLS"
		case .sslPort: "HTTPS port"
		case .sslCertPath: "Certificate path"
		case .sslKeyPath: "Private key path"
		case .authenticationMethod: "Sign-in method"
		case .authenticationRequired: "Require sign-in"
		case .trustedNetworks: "Trusted networks"
		case .proxyEnabled: "Use proxy"
		case .proxyType: "Proxy type"
		case .proxyHostname: "Proxy host"
		case .proxyPort: "Proxy port"
		case .proxyBypassFilter: "Bypass filter"
		case .proxyBypassLocalAddresses: "Bypass local addresses"
		}
	}
}
