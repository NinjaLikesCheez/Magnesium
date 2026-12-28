import CommonUI
import SwiftUI
import SwiftUINavigation

struct EditDelugeServerView: View {
	@Environment(\.dismiss) private var dismiss
	@Environment(TorrentSession.self) private var session
	@Environment(TorrentPreferences.self) private var preferences

	@State private var model = Model()
	@State private var settings: DelugeSettings
	@State private var saveTask: Task<Void, Never>?
	@State private var confirmingRemoval = false
	let original: TorrentServer?

	init(_ server: TorrentServer? = nil) {
		original = server
		_settings = State(initialValue: server.map(DelugeSettings.init(server:)) ?? DelugeSettings())
	}

	var body: some View {
		Form {
			if let original, original.type != .deluge {
				Text("This server type is unavailable. You can remove the saved configuration.")
			} else {
				if original != nil && (settings.address.isEmpty || settings.password.isEmpty) {
					Text("Complete the missing settings to reconnect this server.")
				}
				ServerSettingsSection(name: $settings.name, address: $settings.address) {
					SecureField("Password", text: $settings.password)
						.textContentType(.password)
				}
				BasicAuthenticationSection(basicAuthentication: $settings.basicAuthentication)
			}
			if let original {
				Button("Remove Server", role: .destructive) { confirmingRemoval = true }
					.confirmationDialog(
						"Remove \(original.name) from this device?", isPresented: $confirmingRemoval,
						titleVisibility: .visible
					) {
						Button("Remove Server", role: .destructive) { remove(original) }
					}
			}
		}
		.disabled(saveTask != nil)
		.navigationTitle(original?.name ?? "Add Deluge Server")
		.toolbar {
			if original == nil || original?.type == .deluge {
				ToolbarItem(placement: .confirmationAction) {
					if saveTask != nil {
						ProgressView()
					} else {
						Button("Save", action: save).disabled(!settings.isValid)
					}
				}
			}
		}
		.onDisappear { saveTask?.cancel() }
		.panel(item: $model.error) { error in
			switch error {
			case let .settings(value): ErrorPanelCard(error: value) { model.error = nil }
			case let .preferences(value): ErrorPanelCard(error: value) { model.error = nil }
			case let .session(value): ErrorPanelCard(error: value) { model.error = nil }
			}
		}
	}

	private func remove(_ server: TorrentServer) {
		do {
			try preferences.remove(server: server)
			if session.server?.id == server.id { session.reset() }
			dismiss()
		} catch {
			model.error = .preferences(error)
		}
	}

	private func save() {
		guard saveTask == nil else { return }
		let draft = settings
		saveTask = Task {
			defer { saveTask = nil }
			do {
				let server = try await draft.makeServer()
				guard !Task.isCancelled else { return }
				guard
					!preferences.servers.contains(where: {
						$0.id != server.id && $0.name.localizedCaseInsensitiveCompare(server.name) == .orderedSame
					})
				else {
					model.error = .settings(.invalidState(message: "Choose a unique server name."))
					return
				}
				try preferences.addOrUpdate(server: server)
				if session.server == nil || session.server?.id == server.id {
					try session.setServer(server)
				}
				dismiss()
			} catch let error as TorrentPreferences.Error {
				model.error = .preferences(error)
			} catch let error as TorrentSession.Error {
				model.error = .session(error)
			} catch {
				guard !Task.isCancelled else { return }
				model.error = .settings(error as? ServerSettingsError ?? .unknown(message: error.localizedDescription))
			}
		}
	}
}

extension EditDelugeServerView {
	@Observable
	final class Model {
		var error: Error?

		@CasePathable
		enum Error: Hashable, Identifiable {
			case settings(ServerSettingsError)
			case preferences(TorrentPreferences.Error)
			case session(TorrentSession.Error)
			var id: Self { self }
		}
	}
}
