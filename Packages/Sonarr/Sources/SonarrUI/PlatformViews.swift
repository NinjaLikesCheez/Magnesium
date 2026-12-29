import SwiftUI

extension View {
	@ViewBuilder func sonarrBar() -> some View {
		#if os(tvOS)
			background(.regularMaterial)
		#else
			background(.bar)
		#endif
	}

	@ViewBuilder func selectableText() -> some View {
		#if os(tvOS)
			self
		#else
			textSelection(.enabled)
		#endif
	}
}

struct SonarrDisclosure<Content: View>: View {
	let title: LocalizedStringKey
	let content: Content
	init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
		self.title = title
		self.content = content()
	}
	var body: some View {
		#if os(tvOS)
			Section(title) { content }
		#else
			DisclosureGroup(title) { content }
		#endif
	}
}
