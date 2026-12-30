#if DEBUG
	import CommonArrUI
	import SwiftUI

	/// Synthetic, pushed detail for checking Back clearance and independent artwork actions.
	struct MovieHeroFixture: View {
		let missingPoster: Bool
		@State private var artwork = MediaHeroState(backdropLabel: "Movie backdrop")
		@State private var poster: CGImage?
		private let title = "The Last Observatory Beyond the Northern Sea"

		var body: some View {
			MediaDetailList(title: title, fallback: "Movie", artwork: artwork) {
				MediaArtworkHero(
					title: title, facts: ["2026", "112 min", nil, "PG"],
					overview: "A lighthouse keeper follows a strange signal across the ice.",
					artwork: artwork, poster: poster, posterLabel: "Movie poster", placeholder: "film"
				)
			} content: {
				Section("Cast") {
					ForEach(1...24, id: \.self) { index in Text("Performer \(index)") }
				}
			}
			.task(id: missingPoster) {
				let image = ImageRenderer(
					content: LinearGradient(colors: [.indigo, .teal], startPoint: .top, endPoint: .bottom)
						.overlay { Image(systemName: "moon.stars.fill").font(.largeTitle).foregroundStyle(.white) }
						.frame(width: missingPoster ? 640 : 240, height: 360)
				).cgImage
				poster = missingPoster ? nil : image
				artwork.backdrop = missingPoster ? image : nil
			}
		}
	}

	#Preview("Movie · missing poster") {
		NavigationStack {
			NavigationLink("Movies") { MovieHeroFixture(missingPoster: true) }
		}
	}

	#Preview("Movie · missing backdrop") {
		NavigationStack {
			NavigationLink("Movies") { MovieHeroFixture(missingPoster: false) }
		}
	}
#endif
