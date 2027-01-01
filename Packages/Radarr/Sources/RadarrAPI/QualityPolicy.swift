import Foundation

extension ReleasePolicy {
	private func records(_ key: String) -> [Self] {
		list(key).compactMap {
			guard case .object(let fields) = $0 else { return nil }
			return Self(fields)
		}
	}

	package var items: [Self] {
		get { records("items") }
		set { fields["items"] = .list(newValue.map { .object($0.fields) }) }
	}

	package var formats: [Self] {
		get { records("formatItems") }
		set { fields["formatItems"] = .list(newValue.map { .object($0.fields) }) }
	}

	private func record(_ key: String) -> Self? {
		guard case .object(let fields) = fields[key] else { return nil }
		return Self(fields)
	}

	package var languageID: Int { record("language")?.integer("id") ?? Int.min }
	package mutating func selectLanguage(_ language: ReleasePolicyCatalog.Choice) {
		var value = record("language") ?? Self([:])
		value[int: "id"] = language.id
		value[text: "name"] = language.name
		fields["language"] = .object(value.fields)
	}

	package var qualityID: Int { record("quality")?.integer("id") ?? id }
	package var qualityName: String { record("quality")?[text: "name"] ?? self[text: "name"] }

	package mutating func setAllowed(_ allowed: Bool) {
		self[flag: "allowed"] = allowed
		if !items.isEmpty {
			var children = items
			for index in children.indices { children[index].setAllowed(allowed) }
			items = children
		}
	}

	// Radarr stores lowest preference first. A group can contain qualities, never other groups.
	package mutating func groupWithNext(at index: Int) {
		var rows = items
		guard rows.indices.contains(index), index < rows.count - 1, rows[index].items.isEmpty else { return }
		let leaf = rows.remove(at: index)
		var group = rows[index]
		if group.items.isEmpty {
			let used = Set(rows.map(\.qualityID) + [leaf.qualityID])
			guard let key = (1000...Int(Int32.max)).first(where: { !used.contains($0) }) else { return }
			group = Self(["id": .integer(key), "name": .text("New Group"), "items": .list([.object(group.fields)]),
				"allowed": .flag(group[flag: "allowed"])])
		}
		group.items.insert(leaf, at: 0)
		group.setAllowed(group[flag: "allowed"] || leaf[flag: "allowed"])
		if group.items.contains(where: { $0.qualityID == self[int: "cutoff"] }) { self[int: "cutoff"] = group.id }
		rows[index] = group
		items = rows
	}

	package var canSplit: Bool {
		!items.isEmpty && Set(fields.keys).isSubset(of: ["id", "quality", "items", "name", "allowed"])
	}

	package mutating func split(at index: Int) {
		var rows = items
		guard rows.indices.contains(index), rows[index].canSplit, let best = rows[index].items.last else { return }
		if self[int: "cutoff"] == rows[index].id { self[int: "cutoff"] = best.qualityID }
		let members = rows[index].items
		rows.replaceSubrange(index...index, with: members)
		items = rows
	}

	private var validLeaf: Bool {
		id == 0 && record("quality")?.integer("id") != nil && list("items").isEmpty
			&& self[text: "name"].isEmpty && hasFlag("allowed")
	}

	private var validItem: Bool {
		if validLeaf { return true }
		return validID(id) && record("quality") == nil && hasFlag("allowed")
			&& self[text: "name"].contains { !$0.isWhitespace } && items.count > 1
			&& items.count == list("items").count && items.allSatisfy(\.validLeaf)
	}

	private var leafIDs: [Int] { items.flatMap { $0.items.isEmpty ? [$0.qualityID] : $0.items.map(\.qualityID) } }

	var readableQuality: Bool {
		guard case .list = fields["items"], case .list = fields["formatItems"] else { return false }
		return items.count == list("items").count && items.allSatisfy(\.validItem)
			&& Set(items.map(\.qualityID)).count == items.count && Set(leafIDs).count == leafIDs.count
			&& formats.count == list("formatItems").count && formats.allSatisfy { validID($0[int: "format"]) }
			&& Set(formats.map { $0[int: "format"] }).count == formats.count
	}

	func qualityIssue(schema: Self, languages: [Int]) -> String? {
		guard self[text: "name"].contains(where: { !$0.isWhitespace }) else { return "Enter a profile name." }
		guard languages.contains(languageID) else { return "Choose an available language." }
		guard readableQuality, leafIDs.sorted() == schema.leafIDs.sorted() else {
			return "Name each group and keep every quality exactly once."
		}
		guard let cutoff = integer("cutoff"), items.contains(where: { $0.qualityID == cutoff && $0[flag: "allowed"] })
		else { return "Choose an allowed quality or group as the cutoff." }
		guard formats.map({ $0[int: "format"] }).sorted() == schema.formats.map({ $0[int: "format"] }).sorted()
		else { return "Custom formats changed. Reload before editing scores." }
		let scores = formats.compactMap { $0.integer("score") }
		guard scores.count == formats.count, let minimum = integer("minFormatScore"),
			let target = integer("cutoffFormatScore"), let delta = integer("minUpgradeFormatScore"), delta >= 1
		else { return "Use whole scores and a minimum upgrade increase of at least one." }
		let maximum = scores.filter { $0 > 0 }.reduce(0, +)
		guard Int32(exactly: maximum) != nil, minimum <= maximum else {
			return "Check the minimum score against the sum of positive scores."
		}
		if self[flag: "upgradeAllowed"], target < minimum { return "The upgrade target is below the minimum score." }
		return nil
	}
}
