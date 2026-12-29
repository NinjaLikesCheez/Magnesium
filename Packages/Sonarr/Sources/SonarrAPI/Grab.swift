import Foundation

public struct DestinationClient: Decodable, Identifiable, Sendable {
	public let id: Int
	public let name, `protocol`: String
	public let enable: Bool
}
public struct QualityOption: Decodable, Sendable { public let quality: Named }
public struct GrabOptions: Sendable {
	public var client: Int?
	public var override = false
	public var series: Int?
	public var episodes = Set<Int>()
	public var quality: Int?
	public var languages = Set<Int>()
	public init() {}
	public var complete: Bool {
		!override || (series != nil && !episodes.isEmpty && quality != nil && !languages.isEmpty)
	}
	func body(_ item: Release, scope: ReleaseScope) throws -> SonarrV3.ReleaseResource {
		guard complete, override || item.downloadAllowed == true else { throw Failure.invalidResponse }
		var payload = try SonarrV3.ReleaseResource(
			guid: item.guid, indexerId: SonarrV3.integer(item.indexerId), downloadClientId: client.map(SonarrV3.integer))
		if override, let series, let quality {
			payload.shouldOverride = true
			payload.seriesId = try SonarrV3.integer(series)
			payload.episodeIds = try episodes.sorted().map(SonarrV3.integer)
			payload.quality = try .init(
				quality: .init(id: SonarrV3.integer(quality)),
				revision: .init(
					version: SonarrV3.integer(item.quality?.revision?.version ?? 1),
					real: SonarrV3.integer(item.quality?.revision?.real ?? 0)))
			payload.languages = try languages.sorted().map { try .init(id: SonarrV3.integer($0)) }
		} else {
			switch scope {
			case .episode(_, let id): payload.episodeId = try SonarrV3.integer(id)
			case .season(let series, _): payload.seriesId = try SonarrV3.integer(series)
			case .rss: break
			}
		}
		return payload
	}
}
extension Client {
	public func grab(_ item: Release, scope: ReleaseScope, options: GrabOptions) async throws {
		_ = try await send(.postRelease(), body: options.body(item, scope: scope))
	}
}
