import Foundation

public struct Removal: Sendable {
	public var files = false
	public var exclude = false
	public init() {}
	public func payload(_ ids: Set<Int>) throws -> SonarrV3.SeriesEditorResource {
		guard !ids.isEmpty, ids.allSatisfy({ $0 > 0 }) else { throw ConfigError.outdated }
		return try .init(
			seriesIds: ids.sorted().map(SonarrV3.integer), deleteFiles: files, addImportListExclusion: exclude)
	}
}
extension Client {
	public func removeSeries(_ shows: [Series], options: Removal) async throws {
		let body = try options.payload(Set(shows.map(\.id)))
		try await checkSelection(shows)
		_ = try await send(.deleteSeriesEditor(), body: body)
	}
}
