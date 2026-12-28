import SwiftUI

extension ModuleDefinition {
	public static func preview(id: String, title: String, icon: Image, summary: String) -> Self {
		Self(id: id, title: title, icon: icon, summary: summary, isPreview: true, allowsMultiple: true) { _ in
			PreviewModule(title: title, icon: icon)
		}
	}
}

private struct PreviewModule: MagnesiumFeatureModule {
	let title: String
	let icon: Image

	private var logo: some View {
		icon.resizable().scaledToFit().frame(width: 72, height: 72).accessibilityHidden(true)
	}

	func root(name: String, menu: AnyView) -> some View {
		ModuleStack(menu: menu) {
			ContentUnavailableView {
				Label {
					Text("\(title) Preview")
				} icon: {
					logo
				}
			} description: {
				Text("You can organize this integration now. Server connections aren’t available yet.")
			}
			.navigationTitle(name)
		}
	}

	var settings: some View {
		ContentUnavailableView {
			Label {
				Text("Preview")
			} icon: {
				logo
			}
		} description: {
			Text("Server settings will be available when \(title) support is added.")
		}
		.navigationTitle(title)
	}
}
