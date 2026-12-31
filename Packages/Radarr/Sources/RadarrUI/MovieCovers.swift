import CommonArrUI
import RadarrAPI
import SwiftUI

struct MovieCover: Sendable, Hashable {
	let movieID: Int
	var kind: RadarrClient.CoverKind = .poster
	/// Opaque metadata for cache invalidation only, never a request parameter.
	let revision: String?

	var maxPixels: Int { kind == .poster ? 1080 : 1440 }
}

/// Construct once per connection generation. Copies share the same bounded cache.
struct MovieCovers: Sendable {
	let installationID: UUID
	let generation: UUID
	let fetch: @Sendable (MovieCover) async throws -> Data
	let cache = ArtworkCache()

	func key(_ cover: MovieCover) -> String {
		let scope = "radarr:\(installationID):\(generation)"
		let revision = cover.revision.map { "revision:\($0)" } ?? "unversioned"
		return "\(scope):\(cover.movieID):\(cover.kind.rawValue):\(revision)"
	}

	func cached(_ cover: MovieCover) -> CGImage? {
		cache.cached(key(cover), maxPixels: cover.maxPixels)
	}

	func image(_ cover: MovieCover) async throws -> CGImage? {
		try await cache.image(key(cover), maxPixels: cover.maxPixels) {
			try await fetch(cover)
		}
	}

	func preload(_ covers: [MovieCover]) async {
		await cache.preload(covers) { cover in _ = try? await image(cover) }
	}
}

extension MovieCovers {
	@MainActor init(session: RadarrSession) {
		let generation = session.generation
		self.init(installationID: session.installationID, generation: generation) { @MainActor [weak session] cover in
			guard let session, session.generation == generation else { throw CancellationError() }
			return try await session.withClient { try await $0.cover(cover.movieID, kind: cover.kind) }
		}
	}
}

struct MoviePoster: View {
	let movieID: Int
	let revision: String?
	let covers: MovieCovers

	var body: some View {
		let poster = MovieCover(movieID: movieID, revision: revision)
		let fetch = covers.fetch
		ArtworkPoster(cache: covers.cache, key: covers.key(poster), placeholder: "film") {
			try await fetch(poster)
		}
	}
}
