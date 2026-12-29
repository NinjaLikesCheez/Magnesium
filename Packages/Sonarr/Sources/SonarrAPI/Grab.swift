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
	func body(_ item: Release, scope: ReleaseScope) throws -> Data {
		guard complete, override || item.downloadAllowed == true else { throw Failure.invalidResponse }
		var payload: [String: Any] = ["guid": item.guid, "indexerId": item.indexerId]
		if let client { payload["downloadClientId"] = client }
		if override, let series, let quality {
			payload["shouldOverride"] = true
			payload["seriesId"] = series
			payload["episodeIds"] = episodes.sorted()
			payload["quality"] = [
				"quality": ["id": quality],
				"revision": ["version": item.quality?.revision?.version ?? 1, "real": item.quality?.revision?.real ?? 0],
			]
			payload["languages"] = languages.sorted().map { ["id": $0] }
		} else {
			switch scope {
			case .episode(_, let id): payload["episodeId"] = id
			case .season(let series, _): payload["seriesId"] = series
			case .rss: break
			}
		}
		return try JSONSerialization.data(withJSONObject: payload)
	}
}
extension Client {
	public func grab(_ item: Release, scope: ReleaseScope, options: GrabOptions) async throws {
		_ = try await fetch("release", method: "POST", body: options.body(item, scope: scope))
	}
}
