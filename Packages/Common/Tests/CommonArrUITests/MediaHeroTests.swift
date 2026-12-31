import SwiftUI
import Testing

@testable import CommonArrUI

@Test func heroFadeFollowsWrappingTitlesAndStaysInsideArtwork() {
	let compact = HeroFade.fadeStart(height: 296, caption: 50)
	let wrapped = HeroFade.fadeStart(height: 296, caption: 130)
	#expect(wrapped < compact)
	#expect(compact > 0 && compact <= 0.55)
	#expect(HeroFade.fadeStart(height: 0, caption: 500) == 0)
}

#if os(iOS)
	@MainActor @Test func accessibilityHeroResistsRowCompressionAndReservesTheBar() throws {
		let artwork = MediaHeroState()
		artwork.barHeight = 120
		let hero = MediaHero(
			title: "The Tidal Atlas", facts: ["2013", "Ended", "Beacon", "48 min", "TV-PG"],
			overview: "Two cartographers follow the winter tides to chart an island that appears for one night each year.",
			artwork: artwork
		) { Color.clear } poster: { Color.blue }
		func height(proposed: CGFloat?) throws -> Int {
			let renderer = ImageRenderer(content: hero.dynamicTypeSize(.accessibility2))
			renderer.proposedSize = ProposedViewSize(width: 390, height: proposed)
			return try #require(renderer.cgImage?.height)
		}
		let ideal = try height(proposed: nil)
		let constrained = try height(proposed: 350)
		#expect(constrained == ideal)
		artwork.barHeight = 160
		let tallerBar = try height(proposed: 350)
		#expect(tallerBar == ideal + 40)
	}
#endif

@MainActor @Test func heroCollapsesAtTheCurrentBarHeightAndReopensOnPull() {
	let artwork = MediaHeroState()
	artwork.barHeight = 110
	artwork.bottom = 111
	#expect(!artwork.collapsed)
	artwork.bottom = 110
	#expect(artwork.collapsed)
	artwork.barHeight = 64
	#expect(!artwork.collapsed)
	artwork.bottom = 0
	#expect(artwork.collapsed)
	artwork.bottom = 460
	#expect(!artwork.collapsed)
}

@MainActor @Test func viewerSelectionAndScrollAreLocalToEachDestination() throws {
	let context = try #require(
		CGContext(
			data: nil, width: 2, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
			space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
	let poster = try #require(context.makeImage())
	let movie = MediaHeroState()
	let other = MediaHeroState()
	movie.bottom = 0
	movie.present(poster, label: "Movie poster")
	let first = try #require(movie.selection)
	#expect(first.image === poster)
	#expect(movie.backdrop == nil)
	#expect(other.selection == nil)
	#expect(!other.collapsed)
	movie.selection = nil
	#expect(movie.collapsed)
	movie.presentBackdrop()
	#expect(movie.selection == nil)
	movie.backdrop = poster
	movie.presentBackdrop()
	let second = try #require(movie.selection)
	#expect(second.id != first.id)
	#expect(second.label == movie.backdropLabel)
}
