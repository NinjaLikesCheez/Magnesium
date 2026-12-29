import Foundation

public struct Removal: Sendable {
	public var files = false
	public var exclude = false
	public init() {}
	public func payload(_ ids: Set<Int>) -> Wire {
		.map([
			"seriesIds": .list(ids.sorted().map(Wire.int)), "deleteFiles": .flag(files),
			"addImportListExclusion": .flag(exclude),
		])
	}
}
extension Client {
	public func removeSeries(_ shows: [Series], options: Removal) async throws {
		try await checkSelection(shows)
		let data = try JSONEncoder().encode(options.payload(Set(shows.map(\.id))))
		_ = try await fetch("series/editor", method: "DELETE", body: data)
	}
}
