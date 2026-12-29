import MagnesiumModule
import SwiftUI
import SwiftUINavigation

struct SettingsListView: View {
	@Environment(IntegrationStore.self) private var integrations
	@Environment(\.dismiss) private var dismiss
	@Environment(\.editMode) private var editMode
	@State private var removalFailed = false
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
		.alert("Could not remove local credentials. Unlock your device and retry.", isPresented: $removalFailed) {}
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
			.onDelete { offsets in
				let items = integrations.installed
				for offset in offsets where !integrations.remove(items[offset].id) { removalFailed = true }
				if integrations.installed.isEmpty { editMode?.wrappedValue = .inactive }
			}
		} header: {
			Text("My Integrations")
		} footer: {
			Text("Removal clears local Sonarr credentials but keeps torrent servers. Remote data is never deleted.")
		}
	}

	@Observable
	final class Model {
		var destination: Destination?
		var sheet: Sheet?
		var name = ""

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
