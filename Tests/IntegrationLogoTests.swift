import Foundation
import MagnesiumModule
import SwiftUI
import Testing

@testable import Magnesium

@MainActor
@Test func bundledIntegrationLogosRenderInBothAppearances() throws {
	let suite = UUID().uuidString
	let defaults = try #require(UserDefaults(suiteName: suite))
	defer { defaults.removePersistentDomain(forName: suite) }
	let catalog = IntegrationStore.live(defaults: defaults).available
	let movies = try #require(catalog.first { $0.id == "radarr" })
	#expect(!movies.isPreview && movies.allowsMultiple)

	// A missing package resource renders as an empty image, even when SwiftUI reserves its frame.
	let empty = try #require(ImageRenderer(content: Color.clear.frame(width: 32, height: 32)).uiImage?.pngData())
	var radarr = Set<Data>()
	for scheme in [ColorScheme.light, .dark] {
		var rendered = Set<Data>()
		for definition in catalog {
			let icon = definition.rowIcon.environment(\.colorScheme, scheme)
			let pixels = try #require(ImageRenderer(content: icon).uiImage?.pngData())
			Attachment.record(pixels, named: "\(definition.id)-\(scheme).png")
			#expect(pixels != empty, "Missing \(definition.title) artwork in \(scheme) mode")
			rendered.insert(pixels)
			if definition.id == "radarr" { radarr.insert(pixels) }
		}
		#expect(rendered.count == catalog.count, "Two integrations share the same artwork in \(scheme) mode")
	}
	#expect(radarr.count == 2, "Radarr needs a contrasting outline on dark backgrounds")
}
