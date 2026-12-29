import MagnesiumModule
import SwiftUI

struct IntegrationCatalogSection: View {
	@Environment(IntegrationStore.self) private var integrations
	var didAdd: () -> Void = {}

	var body: some View {
		Section {
			ForEach(integrations.available) { definition in
				Button {
					if integrations.add(definition.id) != nil { didAdd() }
				} label: {
					HStack(spacing: 12) {
						Image(systemName: definition.systemImage)
							.font(.title2)
							.frame(width: 32)
							.foregroundStyle(.tint)
							.accessibilityHidden(true)
						VStack(alignment: .leading, spacing: 3) {
							Text(definition.title).font(.body.weight(.medium))
							Text(definition.isPreview ? "\(definition.summary) · Preview" : definition.summary)
								.font(.subheadline)
								.foregroundStyle(.secondary)
						}
						Spacer()
						Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(.tint)
					}
					.padding(.vertical, 4)
					.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
				.accessibilityLabel("Add \(definition.title)")
				.accessibilityValue(definition.isPreview ? "Preview" : definition.summary)
			}
		} header: {
			if !integrations.installed.isEmpty { Text("Add Integration") }
		} footer: {
			Text("Preview integrations can be added and arranged. They can’t connect to a server yet.")
		}
	}
}
