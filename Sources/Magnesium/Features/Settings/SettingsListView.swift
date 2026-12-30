import MagnesiumModule
import SwiftUI
import SwiftUINavigation

struct SettingsListView: View {
	@Environment(IntegrationStore.self) private var integrations
	@Environment(\.dismiss) private var dismiss
	@Environment(\.editMode) private var editMode
	@State private var model = Model()

	var body: some View {
		List {
			if !integrations.installed.isEmpty {
				installedSection
			}
			if editMode?.wrappedValue.isEditing != true {
				IntegrationCatalogSection { dismiss() }
			}
		}
		.navigationTitle("Integrations")
		.confirmationDialog(
			"Remove “\(model.removal?.name ?? "")”?",
			isPresented: Binding(get: { model.removal != nil }, set: { if !$0 { model.removal = nil } }),
			titleVisibility: .visible, presenting: model.removal
		) { request in
			Button("Remove Integration", role: .destructive) {
				model.confirmRemoval(request, in: integrations)
				if integrations.installed.isEmpty { editMode?.wrappedValue = .inactive }
			}
			Button("Cancel", role: .cancel) {}
		} message: { request in
			Text(request.message)
		}
		.alert("Could not remove local credentials. Unlock your device and retry.", isPresented: $model.removalFailed) {}
		.navigationDestination(item: $model.destination.settings) { id in
			if let item = integrations.installed.first(where: { $0.id == id }) {
				item.settings
					.toolbar {
						Button("Rename", systemImage: "pencil") {
							model.name = item.name
							model.sheet = .rename(item)
						}
					}
					.sheet(item: $model.sheet.rename) { item in
						renameForm(item)
					}
			}
		}
		.toolbar {
			ToolbarItem(placement: .cancellationAction) {
				if !integrations.installed.isEmpty { EditButton() }
			}
			ToolbarItem(placement: .confirmationAction) {
				Button("Close", systemImage: "xmark") { dismiss() }
			}
		}
	}

	private func renameForm(_ item: Integration) -> some View {
		NavigationStack {
			Form {
				Section {
					TextField("Name", text: $model.name)
				} footer: {
					Text("Choose a unique name for this integration.")
				}
			}
			.navigationTitle("Rename Integration")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Cancel") { model.sheet = nil }
				}
				ToolbarItem(placement: .confirmationAction) {
					Button("Save") {
						integrations.rename(item.id, to: model.name)
						model.sheet = nil
					}
					.disabled(!integrations.canRename(item.id, to: model.name))
				}
			}
		}
		.presentationDetents([.medium, .large])
	}

	private var installedSection: some View {
		Section {
			ForEach(integrations.installed) { item in
				Button {
					model.destination = .settings(item.id)
				} label: {
					HStack(spacing: 12) {
						item.definition.rowIcon
						Text(item.name)
						Spacer()
						Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
					}
					.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
			}
			.onMove(perform: integrations.move)
			.onDelete { model.requestRemoval(at: $0, in: integrations) }
		} header: {
			Text("My Integrations")
		} footer: {
			Text("Removal clears local Sonarr or Radarr credentials but keeps torrent servers. Remote data is never deleted.")
		}
	}

	@MainActor @Observable
	final class Model {
		var destination: Destination?
		var sheet: Sheet?
		var name = ""
		var removal: Removal?
		var removalFailed = false

		struct Removal {
			let id: UUID
			let name: String
			let message: String
		}

		func requestRemoval(at offsets: IndexSet, in store: IntegrationStore) {
			guard offsets.count == 1, let index = offsets.first, store.installed.indices.contains(index) else { return }
			let item = store.installed[index]
			let message = switch item.definition.id {
			case "sonarr", "radarr":
				"Its saved credentials and preferences will be deleted from this device. Remote data is unchanged."
			case "torrents":
				"Saved torrent servers, credentials and preferences stay on this device. Remote data is unchanged."
			default:
				"This removes the integration from this device. Remote data is unchanged."
			}
			removal = Removal(id: item.id, name: item.name, message: message)
		}

		func confirmRemoval(_ request: Removal, in store: IntegrationStore) {
			removal = nil
			guard store.installed.contains(where: { $0.id == request.id && $0.name == request.name }) else { return }
			removalFailed = !store.remove(request.id)
		}

		@CasePathable
		enum Sheet {
			case rename(Integration)
		}

		@CasePathable
		enum Destination: Hashable {
			case settings(UUID)
		}
	}
}
