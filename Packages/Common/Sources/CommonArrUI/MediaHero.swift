import SwiftUI

/// Pass the same destination-local state to this list and its hero.
public struct MediaDetailList<Header: View, Content: View>: View {
	private let title: String
	private let fallback: LocalizedStringKey
	private let header: () -> Header
	private let content: () -> Content
	private let artwork: MediaHeroState

	public init(
		title: String, fallback: LocalizedStringKey, artwork: MediaHeroState,
		@ViewBuilder header: @escaping () -> Header, @ViewBuilder content: @escaping () -> Content
	) {
		self.title = title
		self.fallback = fallback
		self.artwork = artwork
		self.header = header
		self.content = content
	}

	public var body: some View {
		@Bindable var artwork = self.artwork
		List {
			Section {
				header()
					.listRowInsets(EdgeInsets())
					.listRowBackground(Color.clear)
					#if !os(tvOS)
						.listRowSeparator(.hidden)
					#endif
			}
			#if os(iOS)
				.listSectionMargins(.horizontal, 0)
			#endif
			content()
		}
		#if os(iOS)
			.navigationTitle(artwork.collapsed ? title : "")
			.toolbarBackground(.hidden, for: .navigationBar)
			.scrollEdgeEffectHidden(true, for: .top)
			.navigationBarTitleDisplayMode(.inline)
			.listStyle(.insetGrouped)
			.listSectionSpacing(10)
			.contentMargins(.top, 0, for: .scrollContent)
			.scrollContentBackground(.hidden)
			.frame(maxHeight: .infinity)
			.background(alignment: .top) { HeroBackdrop(artwork: artwork) }
			.background(Color(uiColor: .systemGroupedBackground))
			.overlay(alignment: .top) { HeroBarFade(artwork: artwork) }
			.coordinateSpace(name: MediaHeroState.space)
			.ignoresSafeArea(.container, edges: .top)
			.onGeometryChange(for: CGFloat.self) {
				$0.safeAreaInsets.top
			} action: {
				artwork.barHeight = $0
			}
		#else
			.navigationTitle(fallback)
		#endif
		#if os(macOS)
			.sheet(item: $artwork.selection) { ArtworkViewer(selection: $0).frame(minWidth: 480, minHeight: 540) }
		#else
			.fullScreenCover(item: $artwork.selection) { ArtworkViewer(selection: $0) }
		#endif
	}
}

/// A detail header with independently available poster and backdrop viewer actions.
public struct MediaArtworkHero: View {
	private let title: String
	private let facts: [String?]
	private let overview: String?
	private let artwork: MediaHeroState
	private let poster: CGImage?
	private let posterLabel: LocalizedStringKey
	private let placeholder: String

	public init(
		title: String, facts: [String?], overview: String?, artwork: MediaHeroState,
		poster: CGImage?, posterLabel: LocalizedStringKey, placeholder: String
	) {
		self.title = title
		self.facts = facts
		self.overview = overview
		self.artwork = artwork
		self.poster = poster
		self.posterLabel = posterLabel
		self.placeholder = placeholder
	}

	public var body: some View {
		MediaHero(title: title, facts: facts, overview: overview, artwork: artwork) {
			if let backdrop = artwork.backdrop { Image(decorative: backdrop, scale: 1).resizable().scaledToFill() }
		} poster: {
			if let poster {
				Button {
					artwork.present(poster, label: posterLabel)
				} label: {
					Image(decorative: poster, scale: 1).resizable().scaledToFit()
				}.buttonStyle(.plain).accessibilityLabel("View poster full screen")
			} else {
				Color.white.opacity(0.1).overlay { Image(systemName: placeholder) }.accessibilityHidden(true)
			}
		}
	}
}

/// Omit artwork for an inline, decorative header (for example, in a form).
public struct MediaHero<Backdrop: View, Cover: View>: View {
	private let title: String
	private let facts: [String?]
	private let overview: String?
	private let artwork: MediaHeroState?
	private let backdrop: () -> Backdrop
	private let poster: () -> Cover
	@Environment(\.dynamicTypeSize) private var size
	@State private var expanded = false
	@State private var captionHeight: CGFloat = 0
	@State private var fullHeight: CGFloat = 0
	@State private var limitedHeight: CGFloat = 0

	public init(
		title: String, facts: [String?], overview: String?, artwork: MediaHeroState? = nil,
		@ViewBuilder backdrop: @escaping () -> Backdrop, @ViewBuilder poster: @escaping () -> Cover
	) {
		self.title = title
		self.facts = facts
		self.overview = overview
		self.artwork = artwork
		self.backdrop = backdrop
		self.poster = poster
	}

	public var body: some View {
		let pinned = artwork?.pinned == true
		// A pushed list can report only the status bar inset while the navigation bar floats over it.
		let minimumInset: CGFloat = pinned && size.isAccessibilitySize ? 100 : 0
		VStack(alignment: .leading, spacing: 16) {
			let layout =
				size.isAccessibilitySize
				? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
				: AnyLayout(HStackLayout(alignment: .bottom, spacing: 16))
			layout {
				poster().frame(width: 96, height: 144).clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityHidden(
					artwork == nil)
				VStack(alignment: .leading, spacing: 6) {
					Text(title).font(.title.bold()).accessibilityAddTraits(.isHeader)
					Text(facts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).font(
						.subheadline.weight(.medium)
					).foregroundStyle(.white.opacity(0.9))
				}.fixedSize(horizontal: false, vertical: true)
					.allowsHitTesting(false)
					.onGeometryChange(for: CGFloat.self) {
						$0.size.height
					} action: {
						captionHeight = $0
					}
			}
			.foregroundStyle(.white)
			.padding(20)
			.padding(.top, max(minimumInset, artwork?.barHeight ?? 0))
			.frame(maxWidth: .infinity, minHeight: 350, alignment: .bottomLeading)
			// Preserve the entire frame, including bar clearance, under a tight list-row proposal.
			.fixedSize(horizontal: false, vertical: size.isAccessibilitySize)
			.background {
				if !pinned {
					Color(white: 0.18).overlay { backdrop() }.clipped().accessibilityHidden(true)
				}
				HeroFade(captionHeight: captionHeight)
				if let artwork, artwork.backdrop != nil {
					Button(action: artwork.presentBackdrop) {
						Color.clear.contentShape(Rectangle())
					}.buttonStyle(.plain).accessibilityLabel("View header artwork full screen")
				}
			}
			.onGeometryChange(for: CGFloat.self) { proxy in
				guard pinned else { return 0 }
				return max(0, proxy.frame(in: .named(MediaHeroState.space)).maxY)
			} action: { bottom in
				if pinned { artwork?.bottom = bottom }
			}
			if let overview, !overview.isEmpty {
				VStack(alignment: .leading, spacing: 0) {
					Text(overview).font(.subheadline).lineLimit(expanded || size.isAccessibilitySize ? nil : 3)
						.fixedSize(horizontal: false, vertical: size.isAccessibilitySize)
						.frame(maxWidth: .infinity, alignment: .leading)
						.background {
							Text(overview).font(.subheadline).fixedSize(horizontal: false, vertical: true)
								.onGeometryChange(for: CGFloat.self) {
									$0.size.height
								} action: {
									fullHeight = $0
								}
								.hidden()
							Text(overview).font(.subheadline).lineLimit(3).fixedSize(horizontal: false, vertical: true)
								.onGeometryChange(for: CGFloat.self) {
									$0.size.height
								} action: {
									limitedHeight = $0
								}
								.hidden()
						}
					if !size.isAccessibilitySize, fullHeight > limitedHeight + 1 {
						Button(expanded ? "Show Less" : "Show More") { expanded.toggle() }
							.font(.subheadline.weight(.medium)).frame(minHeight: 44).buttonStyle(.borderless)
					}
				}

				.padding(.horizontal, 20)
			}
		}
	}
}

struct HeroFade: View {
	let captionHeight: CGFloat
	@Environment(\.accessibilityReduceTransparency) private var reduceTransparency
	@Environment(\.colorSchemeContrast) private var contrast
	var body: some View {
		GeometryReader { proxy in
			let start = Self.fadeStart(height: proxy.size.height, caption: captionHeight)
			let emphasized = reduceTransparency || contrast == .increased
			LinearGradient(
				stops: [
					.init(color: .clear, location: start),
					.init(color: .black.opacity(emphasized ? 0.8 : 0.56), location: start + 0.28),
					.init(color: .black.opacity(emphasized ? 0.96 : 0.78), location: 1),
				], startPoint: .top, endPoint: .bottom)
		}.allowsHitTesting(false)
	}
	nonisolated static func fadeStart(height: CGFloat, caption: CGFloat) -> CGFloat {
		max(0, min(0.55, 1 - (caption + 120) / max(1, height)))
	}
}

/// Own one instance per pushed destination, never in the installation's artwork cache.
@Observable @MainActor public final class MediaHeroState {
	struct Selection: Identifiable {
		let id = UUID()
		let image: CGImage
		let label: LocalizedStringKey
	}

	nonisolated static let space = "MediaDetailsViewport"
	#if os(iOS)
		let pinned = true
	#else
		let pinned = false
	#endif
	var bottom: CGFloat = 350 {
		didSet { updateCollapse() }
	}
	var barHeight: CGFloat = 0 {
		didSet { updateCollapse() }
	}
	private(set) var collapsed = false

	// Only invalidate the detail list when the title crosses the navigation bar.
	private func updateCollapse() {
		collapsed = bottom <= barHeight
	}

	let backdropLabel: LocalizedStringKey
	public var backdrop: CGImage?
	var selection: Selection?

	public init(backdropLabel: LocalizedStringKey = "Header artwork") {
		self.backdropLabel = backdropLabel
	}

	func presentBackdrop() {
		guard let backdrop else { return }
		present(backdrop, label: backdropLabel)
	}

	func present(_ image: CGImage, label: LocalizedStringKey) {
		selection = Selection(image: image, label: label)
	}
}

#if os(iOS)
	private struct HeroBarFade: View {
		let artwork: MediaHeroState

		var body: some View {
			Rectangle().fill(.thickMaterial)
				.frame(height: artwork.barHeight + 24)
				.mask {
					VStack(spacing: 0) {
						Color.black
						LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
							.frame(height: 24)
					}
				}
				.opacity(min(1, max(0, 1 - (artwork.bottom - artwork.barHeight) / 64)))
				.allowsHitTesting(false)
				.accessibilityHidden(true)
		}
	}

	private struct HeroBackdrop: View {
		let artwork: MediaHeroState

		var body: some View {
			// Keep the upper edge fixed even when the refresh control moves the first row.
			Color(white: 0.18)
				.frame(height: artwork.bottom)
				.overlay {
					if let image = artwork.backdrop {
						Image(decorative: image, scale: 1).resizable().scaledToFill()
					}
				}
				.overlay(alignment: .top) {
					LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom)
						.frame(height: 180)
				}
				.clipped()
				.allowsHitTesting(false)
				.accessibilityHidden(true)
		}
	}
#endif

private struct ArtworkViewer: View {
	let selection: MediaHeroState.Selection
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		ZStack {
			Color.black.ignoresSafeArea()
			Image(decorative: selection.image, scale: 1).resizable().scaledToFit()
				.accessibilityLabel(selection.label)
		}
		.overlay(alignment: .topTrailing) {
			Button("Close", systemImage: "xmark") { dismiss() }
				.labelStyle(.iconOnly)
				#if !os(visionOS)
					.buttonStyle(.glass)
				#endif
				.controlSize(.large).padding()
		}
		.preferredColorScheme(.dark)
	}
}
