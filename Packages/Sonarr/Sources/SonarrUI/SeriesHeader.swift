import SonarrAPI
import SwiftUI

struct SeriesHeader: View {
	let show: Series
	let library: Library
	let toggle: () -> Void
	let information: () -> Void

	let artwork: SeriesArtwork
	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			SeriesArtworkHero(
				id: show.id, library: library, title: show.title,
				facts: [show.subtitle, show.network, show.runtime.flatMap { $0 > 0 ? "\($0) min" : nil }, show.certification],
				overview: show.overview, artwork: artwork
			)
			ViewThatFits(in: .horizontal) {
				HStack { controls }
				VStack(alignment: .leading) { controls }
			}.padding(.horizontal, 20)
		}.labelStyle(.titleAndIcon)
	}
}

struct BackdropRequest: Equatable {
	let series: Int?
	let still: URL?
}

struct SeriesArtworkHero: View {
	let id: Int?
	let library: Library
	let title: String
	let facts: [String?]
	var overview: String?
	var still: URL?
	let artwork: SeriesArtwork
	@Environment(\.scenePhase) private var phase

	var body: some View {
		let request = BackdropRequest(series: id, still: still)
		SeriesHero(title: title, facts: facts, overview: overview, artwork: artwork) {
			if let backdrop = artwork.backdrop { Image(decorative: backdrop, scale: 1).resizable().scaledToFill() }
		} poster: {
			if let poster = artwork.poster {
				Button {
					artwork.selection = .init(image: poster, label: "Series poster")
				} label: {
					Image(decorative: poster, scale: 1).resizable().scaledToFit()
				}.buttonStyle(.plain).accessibilityLabel("View poster full screen")
			} else {
				Color.white.opacity(0.1)
					.overlay { Image(systemName: id == nil ? "tray.and.arrow.down" : "tv") }
					.accessibilityHidden(true)
			}
		}
		.task(id: phase == .active ? request : nil) {
			guard phase == .active, !Task.isCancelled else { return }
			if artwork.request != request {
				artwork.request = request
				artwork.backdrop = nil
			}
			if let still, let image = await PublicArtworkCache.shared.image(still, maxPixels: 1440) {
				if !Task.isCancelled { artwork.backdrop = image }
				return
			}
			guard let id, !Task.isCancelled else { return }
			let image = try? await library.covers.image(id, client: library.client, kind: .fanart)
			if !Task.isCancelled { artwork.backdrop = image }
		}
		.task(id: phase == .active ? id : nil) {
			guard phase == .active, let id else { return }
			let image = try? await library.covers.image(id, client: library.client)
			if !Task.isCancelled { artwork.poster = image }
		}
	}
}

struct ArtworkDetailList<Header: View, Content: View>: View {
	let title: String
	let fallback: LocalizedStringKey
	@ViewBuilder let header: (SeriesArtwork) -> Header
	@ViewBuilder let content: () -> Content
	@State private var artwork = SeriesArtwork()

	var body: some View {
		List {
			Section {
				header(artwork)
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
			.background(alignment: .top) { SeriesBackdrop(artwork: artwork) }
			.background(Color(uiColor: .systemGroupedBackground))
			.overlay(alignment: .top) { SeriesBarFade(artwork: artwork) }
			.coordinateSpace(name: SeriesArtwork.space)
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
			.sheet(item: $artwork.selection) { SeriesArtworkViewer(selection: $0).frame(minWidth: 480, minHeight: 540) }
		#else
			.fullScreenCover(item: $artwork.selection) { SeriesArtworkViewer(selection: $0) }
		#endif
	}
}

extension SeriesHeader {
	@ViewBuilder private var controls: some View {
		let busy = library.isMonitoring(show.id, .series(!show.monitored))
		Button(action: toggle) {
			Label(show.monitored ? "Monitored" : "Unmonitored", systemImage: show.monitored ? "bookmark.fill" : "bookmark")
				.font(.subheadline).frame(minHeight: 44)
		}.buttonStyle(.borderless).disabled(busy).actionProgress(busy, "Updating monitoring")
		Spacer(minLength: 8)
		Button(action: information) {
			Label("More Info", systemImage: "info.circle").font(.subheadline).frame(minHeight: 44)
		}.buttonStyle(.borderless)
	}
}

struct AddSeriesHeader: View {
	let show: LookupHit.Record
	var body: some View {
		let count = show.seasons?.filter { $0.seasonNumber > 0 }.count
		SeriesHero(
			title: show.title,
			facts: [
				show.year.map(String.init), show.status?.capitalized, show.network, show.originalLanguage?.name,
				count.map { $0 == 1 ? "1 season" : "\($0) seasons" },
			], overview: show.overview
		) {
			PublicArtwork(url: show.fanart, maxPixels: 1440) { image in
				image.resizable().scaledToFill()
			} placeholder: {
				Color.clear
			}
		} poster: {
			PublicArtwork(url: show.poster, maxPixels: 640) { image in
				image.resizable().scaledToFill()
			} placeholder: {
				Color.white.opacity(0.1).overlay { Image(systemName: "tv") }
			}
		}
	}
}

struct SeriesHero<Backdrop: View, Cover: View>: View {
	let title: String
	let facts: [String?]
	let overview: String?
	var artwork: SeriesArtwork?
	@ViewBuilder let backdrop: () -> Backdrop
	@ViewBuilder let poster: () -> Cover
	@Environment(\.dynamicTypeSize) private var size
	@State private var expanded = false
	@State private var captionHeight: CGFloat = 0
	@State private var fullHeight: CGFloat = 0
	@State private var limitedHeight: CGFloat = 0

	var body: some View {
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
			.background {
				if !pinned {
					Color(white: 0.18).overlay { backdrop() }.clipped().accessibilityHidden(true)
				}
				HeroFade(captionHeight: captionHeight)
				if let artwork, let image = artwork.backdrop {
					Button {
						artwork.selection = .init(image: image, label: "Header artwork")
					} label: {
						Color.clear.contentShape(Rectangle())
					}.buttonStyle(.plain).accessibilityLabel("View header artwork full screen")
				}
			}
			.onGeometryChange(for: CGFloat.self) { proxy in
				guard pinned else { return 0 }
				return max(0, proxy.frame(in: .named(SeriesArtwork.space)).maxY)
			} action: { bottom in
				if pinned { artwork?.bottom = bottom }
			}
			if let overview, !overview.isEmpty {
				VStack(alignment: .leading, spacing: 0) {
					Text(overview).font(.subheadline).lineLimit(expanded || size.isAccessibilitySize ? nil : 3)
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

struct EpisodeStatus: View {
	let episode: Episode
	var quality: String?
	var body: some View {
		let availability = episode.availability(at: .now)
		let symbol =
			episode.hasFile ? "checkmark.circle.fill" : (availability == "Unaired" ? "clock" : "exclamationmark.circle")
		Label {
			Text(quality ?? availability)
		} icon: {
			Image(systemName: symbol).foregroundStyle(
				episode.hasFile ? Color.teal : availability == "Missing" ? Color.orange : Color.secondary)
		}.font(.subheadline).accessibilityLabel([availability, quality].compactMap { $0 }.joined(separator: ", "))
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

@Observable @MainActor final class SeriesArtwork {
	struct Selection: Identifiable {
		let id = UUID()
		let image: CGImage
		let label: LocalizedStringKey
	}

	nonisolated static let space = "SeriesDetailsViewport"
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

	// Only invalidate the season list when the title crosses the navigation bar.
	private func updateCollapse() {
		collapsed = bottom <= barHeight
	}

	var request: BackdropRequest?
	var backdrop: CGImage?
	var poster: CGImage?
	var selection: Selection?
}

#if os(iOS)
	struct SeriesBarFade: View {
		let artwork: SeriesArtwork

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

	struct SeriesBackdrop: View {
		let artwork: SeriesArtwork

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

struct SeriesArtworkViewer: View {
	let selection: SeriesArtwork.Selection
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
