import SwiftUI

extension ModuleDefinition {
	public static func preview(id: String, title: String, systemImage: String, summary: String) -> Self {
		Self(id: id, title: title, systemImage: systemImage, summary: summary, isPreview: true, allowsMultiple: true) { _ in
			PreviewModule(title: title, systemImage: systemImage)
		}
	}
}

private struct PreviewModule: MagnesiumFeatureModule {
	let title: String
	let systemImage: String

	func root(name: String, menu: AnyView) -> some View {
		ModuleStack(menu: menu) {
			ContentUnavailableView {
				Label("\(title) Preview", systemImage: systemImage)
			} description: {
				Text("You can organize this integration now. Server connections aren’t available yet.")
			}
			.navigationTitle(name)
		}
	}

	var settings: some View {
		ContentUnavailableView {
			Label("Preview", systemImage: systemImage)
		} description: {
			Text("Server settings will be available when \(title) support is added.")
		}
		.navigationTitle(title)
	}
}
