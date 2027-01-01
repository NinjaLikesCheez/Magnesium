import CommonUI
import SwiftUI
import TautulliAPI

struct ConnectionForm: View {
	@State private var model: Model
	let name: String
	let changed: () -> Void

	init(session: ServerSession, name: String, changed: @escaping () -> Void = {}) {
		_model = State(initialValue: Model(session: session))
		self.name = name
		self.changed = changed
	}

	var body: some View {
		Form {
			if let problem = model.session.storageProblem {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") { model.session.restore() }
			} else {
				if model.session.connection?.isHTTPS == true {
					EndpointSettings(model: model, changed: changed).disabled(model.attempt != nil)
				}
				fields.id(model.editingAlternate).disabled(model.attempt != nil)
				actions
			}
		}
		.navigationTitle(name)
		.task(id: model.attempt) { [token = model.attempt] in
			if let token { await model.test(token) }
		}
		.onDisappear { model.cancel() }
		.panel(item: $model.mismatch) { error in
			ErrorPanelCard(error: error) { model.mismatch = nil }
		}
		.panel(item: $model.problem) { problem in
			ErrorPanelCard(error: problem) { model.problem = nil }
		}
	}

	@ViewBuilder private var fields: some View {
		Section {
			TextField("Server URL including base path", text: $model.address)
				.keyboardType(.URL).privacySensitive()
			SecureField(model.canReuse ? "Leave blank to keep saved key" : "API key", text: $model.key)
				.accessibilityLabel("API key")
		} header: {
			Text(model.session.connection == nil ? "Connect to Tautulli" : "Edit Connection")
		} footer: {
			Text("Find the API key in Tautulli’s Settings → Web Interface. Use HTTPS. HTTP exposes keys and activity.")
			if model.session.connection == nil {
				Text("QR pairing isn’t supported. Enter the server URL and API key manually.")
			}
		}
		.textInputAutocapitalization(.never).autocorrectionDisabled()

		Section("Custom Headers") {
			if model.canReuse, model.savedEndpoint?.headers.isEmpty == false {
				Toggle("Keep saved headers", isOn: $model.keepHeaders)
			}
			if !model.usingSavedHeaders {
				ForEach($model.headers) { $header in
					VStack {
						TextField("Header name", text: $header.name)
						SecureField("Header value", text: $header.value)
					}
				}
				.onDelete { model.headers.remove(atOffsets: $0) }
				Button("Add Header", systemImage: "plus") { model.headers.append(Header()) }
			}
		}
		.textInputAutocapitalization(.never).autocorrectionDisabled()
	}

	@ViewBuilder private var actions: some View {
		Section {
			if model.attempt != nil {
				ProgressView("Testing connection")
				Button("Cancel", role: .cancel) { model.cancel() }
			} else if model.tested != nil {
				Label(model.plexOffline ? "Connected • Plex offline" : "Connected", systemImage: "checkmark.circle")
				Button(model.editingAlternate ? "Save Alternate" : "Save Connection") {
					if model.saveTested() { changed() }
				}
				if model.editingAlternate {
					Button("Save and Switch to Alternate") {
						if model.saveTested(switchToAlternate: true) { changed() }
					}
				}
			} else {
				if let destination = try? model.candidate().address {
					Text("Send key and headers to: \(destination)").privacySensitive()
				}
				Button("Test Connection", systemImage: "network") { model.beginTest() }
					.disabled(model.address.isEmpty || (!model.canReuse && model.key.isEmpty))
			}
		}
		if !model.session.isConfigured && model.attempt == nil {
			Section {
				Button("Try Demo") { if model.tryDemo() { changed() } }
			} footer: {
				Text("Explore sample activity without connecting to a server.")
			}
		}
	}
}

extension ConnectionForm {
	struct Header: Identifiable {
		let id = UUID()
		var name = ""
		var value = ""
	}

	@MainActor @Observable
	final class Model {
		let session: ServerSession
		private let generation: UUID
		var address: String {
			didSet {
				key = ""
				headers = []
				keepHeaders = true
			}
		}
		var key = "" { didSet { cancel() } }
		var headers: [Header] = [] { didSet { cancel() } }
		var keepHeaders = true { didSet { cancel() } }
		var problem: Problem?
		private(set) var attempt: UUID?
		private(set) var tested: Connection?
		private(set) var plexOffline = false
		private(set) var editingAlternate = false
		private var verifiedIdentity: String?
		var mismatch: EndpointMismatch?
		var savedEndpoint: Connection? { editingAlternate ? session.alternate : session.connection }

		func selectAlternate(_ alternate: Bool) {
			editingAlternate = alternate
			address = savedEndpoint?.address ?? ""
		}

		init(session: ServerSession) {
			self.session = session
			generation = session.generation
			address = session.connection?.address ?? ""
		}

		var canReuse: Bool {
			guard let saved = savedEndpoint, session.generation == generation else { return false }
			return address.utf8.elementsEqual(saved.address.utf8)
		}

		var usingSavedHeaders: Bool { canReuse && keepHeaders && savedEndpoint?.headers.isEmpty == false }

		func candidate() throws -> Connection {
			guard session.generation == generation else { throw Problem.storage }
			if editingAlternate || session.connection?.isHTTPS == true {
				guard URLComponents(string: address)?.scheme?.lowercased() == "https" else {
					throw TautulliError.invalidConnection
				}
			}
			if editingAlternate {
				guard let active = session.connection, active.isHTTPS, active.address != address else {
					throw TautulliError.invalidConnection
				}
			} else if session.alternate?.address == address {
				throw TautulliError.invalidConnection
			}
			let secret = canReuse && key.isEmpty ? savedEndpoint?.apiKey ?? "" : key
			guard !secret.isEmpty else { throw TautulliError.invalidConnection }
			var values: [String: String] = [:]
			if usingSavedHeaders {
				values = savedEndpoint?.headers ?? [:]
			} else {
				var names = Set<String>()
				for header in headers {
					guard names.insert(header.name.lowercased()).inserted else { throw TautulliError.invalidConnection }
					values[header.name] = header.value
				}
			}
			return try Connection(address: address, apiKey: secret, headers: values)
		}

		func cancel() {
			attempt = nil
			tested = nil
			verifiedIdentity = nil
			mismatch = nil
			plexOffline = false
			problem = nil
		}

		func beginTest() {
			cancel()
			attempt = UUID()
		}

		func test(
			_ token: UUID,
			probe: @MainActor (Connection) async throws -> Void = { _ = try await TautulliClient(connection: $0).activity() }
		) async {
			await verify(token, identity: { try await TautulliClient(connection: $0).endpointIdentity() }, probe: probe)
		}

		func verify(
			_ token: UUID, identity: @MainActor (Connection) async throws -> String,
			probe: @MainActor (Connection) async throws -> Void
		) async {
			func current() -> Bool { attempt == token && session.generation == generation && !Task.isCancelled }
			guard current() else { return }
			defer { if attempt == token { attempt = nil } }
			do {
				let draft = try candidate()
				var pin = session.endpointIdentity
				if editingAlternate, pin == nil, let active = session.connection {
					pin = try await identity(active)
					guard current() else { return }
				}
				if let pin {
					let observed = try await identity(draft)
					guard current() else { return }
					guard !pin.isEmpty, pin == observed else {
						mismatch = EndpointMismatch()
						return
					}
				}
				var offline = false
				do {
					try await probe(draft)
				} catch TautulliError.plexOffline {
					offline = true
				}
				guard attempt == token, session.generation == generation, !Task.isCancelled else { return }
				verifiedIdentity = pin
				tested = draft
				plexOffline = offline
			} catch {
				guard attempt == token, session.generation == generation, !Task.isCancelled else { return }
				problem = Problem(error)
			}
		}

		func saveTested(switchToAlternate: Bool = false) -> Bool {
			guard let tested, attempt == nil, editingAlternate || !switchToAlternate else { return false }
			if editingAlternate {
				guard let active = session.connection, let verifiedIdentity else { return false }
				return save(
					.paired(
						active: switchToAlternate ? tested : active, alternate: switchToAlternate ? active : tested,
						identity: verifiedIdentity))
			}
			if let alternate = session.alternate {
				guard let verifiedIdentity else { return false }
				return save(.paired(active: tested, alternate: alternate, identity: verifiedIdentity))
			}
			return save(.server(tested))
		}

		func forgetAlternate() -> Bool {
			guard editingAlternate, let active = session.connection, session.alternate != nil else { return false }
			return save(.server(active))
		}

		func tryDemo() -> Bool { !session.isConfigured && save(.demo) }

		private func save(_ value: ServerSession.Configuration) -> Bool {
			do {
				try session.save(value, generation: generation)
				cancel()
				return true
			} catch {
				problem = Problem(error)
				return false
			}
		}
	}
}
