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
