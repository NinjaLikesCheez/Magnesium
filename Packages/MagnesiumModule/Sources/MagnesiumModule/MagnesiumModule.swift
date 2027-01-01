import SwiftUI

/// A module owns its entire navigation stack, including setup and recovery.
/// Settings are pushed onto the host's settings stack.
@MainActor
public protocol MagnesiumFeatureModule {
	associatedtype Root: View
	associatedtype Settings: View

	func root(name: String, menu: AnyView) -> Root
	var settings: Settings { get }
	func mediaDestination(for reference: MediaReference, name: String) -> AnyView?
}

public enum MediaReference: Hashable, Sendable {
	case movie(tmdb: Int)
	case episode(seriesTVDB: Int, season: Int, episode: Int)
}

extension MagnesiumFeatureModule {
	public func mediaDestination(for reference: MediaReference, name: String) -> AnyView? { nil }
}

/// Metadata is available without starting a session or constructing a feature.
@MainActor
public struct ModuleDefinition: Identifiable {
	public let id: String
	public let title: String
	public let icon: Image
	public let summary: String
	public let isPreview: Bool
	public let allowsMultiple: Bool
	let migrate: @MainActor () -> Bool
	let cleanup: @MainActor (UUID) throws -> Void
	let make: @MainActor (UUID) -> any MagnesiumFeatureModule

	public init(
		id: String, title: String, icon: Image, summary: String,
		isPreview: Bool = false, allowsMultiple: Bool = false,
		migrate: @escaping @MainActor () -> Bool = { false },
		cleanup: @escaping @MainActor (UUID) throws -> Void = { _ in },
		make: @escaping @MainActor (UUID) -> any MagnesiumFeatureModule
	) {
		self.id = id
		self.title = title
		self.icon = icon
		self.summary = summary
		self.isPreview = isPreview
		self.allowsMultiple = allowsMultiple
		self.migrate = migrate
		self.cleanup = cleanup
		self.make = make
	}
}

/// The switcher stays on the root screen, leaving pushed screens' back buttons alone.
public struct ModuleStack<Content: View>: View {
	private let menu: AnyView
	private let content: Content

	public init(menu: AnyView, @ViewBuilder content: () -> Content) {
		self.menu = menu
		self.content = content()
	}

	public var body: some View {
		NavigationStack {
			content.toolbar {
				#if os(macOS)
					ToolbarItem(placement: .navigation) { menu }
				#else
					ToolbarItem(placement: .topBarLeading) { menu }
				#endif
			}
		}
	}
}
