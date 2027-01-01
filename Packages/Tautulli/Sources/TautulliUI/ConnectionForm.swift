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
				fields.disabled(model.attempt != nil)
				actions
			}
		}
		.navigationTitle(name)
		.task(id: model.attempt) { [token = model.attempt] in
			if let token { await model.test(token) }
		}
		.onDisappear { model.cancel() }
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
		}
		.textInputAutocapitalization(.never).autocorrectionDisabled()

		Section("Custom Headers") {
			if model.canReuse, model.session.connection?.headers.isEmpty == false {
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
			} else if let tested = model.tested {
				Label(model.plexOffline ? "Connected • Plex offline" : "Connected", systemImage: "checkmark.circle")
				Button("Save Connection") { if model.save(.server(tested)) { changed() } }
			} else {
				Button("Test Connection", systemImage: "network") { model.beginTest() }
					.disabled(model.address.isEmpty || (!model.canReuse && model.key.isEmpty))
			}
		}
		if !model.session.isConfigured && model.attempt == nil {
			Section {
				Button("Try Demo") { if model.save(.demo) { changed() } }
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

		init(session: ServerSession) {
			self.session = session
			generation = session.generation
			address = session.connection?.address ?? ""
		}

		var canReuse: Bool {
			guard let saved = session.connection, session.generation == generation else { return false }
			return address.utf8.elementsEqual(saved.address.utf8)
		}

		var usingSavedHeaders: Bool { canReuse && keepHeaders && session.connection?.headers.isEmpty == false }

		func candidate() throws -> Connection {
			guard session.generation == generation else { throw Problem.storage }
			let secret = canReuse && key.isEmpty ? session.connection?.apiKey ?? "" : key
			guard !secret.isEmpty else { throw TautulliError.invalidConnection }
			var values: [String: String] = [:]
			if usingSavedHeaders {
				values = session.connection?.headers ?? [:]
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
			guard attempt == token, !Task.isCancelled else { return }
			defer { if attempt == token { attempt = nil } }
			do {
				let draft = try candidate()
				var offline = false
				do {
					try await probe(draft)
				} catch TautulliError.plexOffline {
					offline = true
				}
				guard attempt == token, session.generation == generation, !Task.isCancelled else { return }
				tested = draft
				plexOffline = offline
			} catch {
				guard attempt == token, session.generation == generation, !Task.isCancelled else { return }
				problem = Problem(error)
			}
		}

		func save(_ value: ServerSession.Configuration) -> Bool {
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
