import Foundation

extension Wire {
	public var qualityID: Int? { self["quality"]["id"].integer ?? self["id"].integer }
	public var qualityName: String { self["name"].string.isEmpty ? self["quality"]["name"].string : self["name"].string }
	public var validCutoff: Bool {
		guard self["upgradeAllowed"].enabled else { return true }
		return self["items"].items.contains { $0["allowed"].enabled && $0.qualityID == self["cutoff"].integer }
	}
	public func addingFormats(_ formats: [Wire]) -> Wire {
		var copy = self
		var scores = self["formatItems"].items
		for format in formats where !scores.contains(where: { $0["format"] == format["id"] }) {
			scores.append(.map(["format": format["id"], "name": format["name"], "score": .int(0)]))
		}
		copy["formatItems"] = .list(scores)
		return copy
	}
}
