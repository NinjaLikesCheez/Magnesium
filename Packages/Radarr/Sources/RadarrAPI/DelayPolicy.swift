import Foundation

extension ReleasePolicy {
	static let newDelay = Self([
		"enableUsenet": .flag(true), "enableTorrent": .flag(true), "preferredProtocol": .text("usenet"),
		"usenetDelay": .integer(0), "torrentDelay": .integer(0), "bypassIfHighestQuality": .flag(false),
		"bypassIfAboveCustomFormatScore": .flag(false), "minimumCustomFormatScore": .integer(0), "tags": .list([]),
	])

	func hasFlag(_ key: String) -> Bool {
		if case .flag = fields[key] { return true }
		return false
	}

	func delayIssue(others: [Self]) -> String? {
		guard (id == 1) == tags.isEmpty else { return "Only the fallback profile can have no tags." }
		if others.contains(where: { !$0.tags.isDisjoint(with: tags) }) { return "A tag belongs to another delay profile." }
		let preferred = self[text: "preferredProtocol"]
		guard (preferred == "usenet" && self[flag: "enableUsenet"]) || (preferred == "torrent" && self[flag: "enableTorrent"])
		else { return "Enable the preferred protocol or select another preference." }
		guard let usenet = integer("usenetDelay"), let torrent = integer("torrentDelay"), usenet >= 0, torrent >= 0,
			integer("minimumCustomFormatScore") != nil else { return "Check the score and enter nonnegative delays." }
		return nil
	}
}
