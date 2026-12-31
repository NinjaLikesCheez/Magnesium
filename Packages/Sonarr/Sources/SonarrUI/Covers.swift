import CommonArrUI
import SonarrAPI
import SwiftUI

/// The library owns one cache for the lifetime of its connection.
struct Covers: Sendable {
	enum Kind: String, Sendable {
		case poster, fanart

		func key(_ id: Int) -> String { "\(rawValue):\(id)" }
		var maxPixels: Int { self == .poster ? 1080 : 1440 }
	}

	let cache = ArtworkCache()

	func data(_ id: Int, client: Client, kind: Kind = .poster) async throws -> Data {
		try await cache.data(kind.key(id)) { try await fetch(id, client: client, kind: kind) }
	}

	private func fetch(_ id: Int, client: Client, kind: Kind) async throws -> Data {
		switch kind {
		case .poster: try await client.poster(id)
		case .fanart: try await client.fanart(id)
		}
	}

	func preload(_ ids: [Int], client: Client) async {
		await cache.preload(ids) { id in _ = try? await image(id, client: client) }
	}

	func cached(_ id: Int, kind: Kind = .poster) -> CGImage? {
		cache.cached(kind.key(id), maxPixels: kind.maxPixels)
	}

	func image(_ id: Int, client: Client, kind: Kind = .poster) async throws -> CGImage? {
		try await cache.image(kind.key(id), maxPixels: kind.maxPixels) {
			try await fetch(id, client: client, kind: kind)
		}
	}
}

struct Poster: View {
	let id: Int
	let library: Library

	var body: some View {
		let client = library.client
		let seriesID = id
		ArtworkPoster(cache: library.covers.cache, key: Covers.Kind.poster.key(seriesID), placeholder: "tv") {
			try await client.poster(seriesID)
		}
	}
}
