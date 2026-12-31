import Foundation

package enum ReleasePolicyKind: String, CaseIterable, Sendable {
	case quality = "qualityprofile", delay = "delayprofile", terms = "releaseprofile"
}

/// Patch only edited keys, including within a group or score. Do not rebuild a
/// resource from the subset of fields this client knows how to display.
package struct ReleasePolicy: Codable, Sendable, Equatable, Identifiable, CustomStringConvertible {
	var fields: [String: FilterValue]
	package var description: String { "Radarr profile (redacted)" }
	package var id: Int { self[int: "id"] }

	// Swift String equality folds canonically equivalent spellings; a regex need not.
	package static func == (lhs: Self, rhs: Self) -> Bool {
		lhs.fields == rhs.fields && (lhs.fields["required"] == nil && lhs.fields["ignored"] == nil || lhs.exactTerms(rhs))
	}

	init(_ fields: [String: FilterValue]) { self.fields = fields }
	package init(from decoder: Decoder) throws { fields = try [String: FilterValue](from: decoder) }
	package func encode(to encoder: Encoder) throws { try fields.encode(to: encoder) }

	func integer(_ key: String) -> Int? {
		guard case .integer(let value) = fields[key], Int32(exactly: value) != nil else { return nil }
		return value
	}

	package subscript(int key: String) -> Int {
		get { integer(key) ?? 0 }
		set { fields[key] = .integer(newValue) }
	}

	package subscript(flag key: String) -> Bool {
		get { fields[key] == .flag(true) }
		set { fields[key] = .flag(newValue) }
	}

	package subscript(text key: String) -> String {
		get {
			guard case .text(let value) = fields[key] else { return "" }
			return value
		}
		set { fields[key] = .text(newValue) }
	}

	func list(_ key: String) -> [FilterValue] {
		guard case .list(let values) = fields[key] else { return [] }
		return values
	}

	package var tags: Set<Int> {
		get {
			Set(list("tags").compactMap { value -> Int? in
				guard case .integer(let tag) = value else { return nil }
				return tag
			})
		}
		set { fields["tags"] = .list(newValue.sorted().map(FilterValue.integer)) }
	}

	package func duplicate() -> Self {
		var copy = self
		copy.fields["id"] = nil
		copy[text: "name"] += " Copy"
		return copy
	}
}

package enum ReleasePolicyChange: Equatable, Sendable {
	case save(ReleasePolicy), delete(Int), raise(Int)
}

package struct ReleasePolicyCatalog: Equatable, Sendable {
	package struct Choice: Decodable, Equatable, Identifiable, Sendable {
		package let id: Int
		package let name: String
	}
	package let kind: ReleasePolicyKind
	package let rows: [ReleasePolicy]
	package let template: ReleasePolicy
	package let choices: [Choice]
	package let tags: [MovieAddChoices.Tag]

	package func issue(_ draft: ReleasePolicy) -> String? {
		if kind != .quality {
			guard case .list(let values) = draft.fields["tags"], values.count == draft.tags.count,
				draft.tags.isSubset(of: tags.map(\.id)) else { return "Remove unavailable tags before saving." }
		}
		switch kind {
		case .quality:
			let name = draft[text: "name"].trimmingCharacters(in: .whitespacesAndNewlines)
			if rows.contains(where: { $0.id != draft.id && $0[text: "name"].caseInsensitiveCompare(name) == .orderedSame }) {
				return "Choose a unique profile name."
			}
			return draft.qualityIssue(schema: template, languages: choices.map(\.id))
		case .delay: return draft.delayIssue(others: rows.filter { $0.id != draft.id })
		case .terms: return draft.termsIssue(indexers: choices.map(\.id))
		}
	}

	package func allows(_ change: ReleasePolicyChange) -> Bool {
		switch change {
		case .save(let draft):
			let source = rows.first { $0.id == draft.id }
			guard source != draft, draft.id == 0 || source != nil else { return false }
			if kind == .delay, draft.fields["order"] != source?.fields["order"] { return false }
			return issue(draft) == nil
		case .delete(let id): return (kind != .delay || id != 1) && rows.contains { $0.id == id }
		case .raise(let id): return kind == .delay && id != 1 && rows.dropFirst().contains { $0.id == id }
		}
	}

	func movedIDs(_ id: Int) -> [Int] {
		var ids = rows.map(\.id)
		if let index = ids.firstIndex(of: id), index > 0 { ids.swapAt(index, index - 1) }
		return ids
	}

	package func confirms(_ change: ReleasePolicyChange, from before: Self, savedID: Int?) -> Bool {
		guard kind == before.kind else { return false }
		switch change {
		case .delete(let id): return !rows.contains { $0.id == id }
		case .raise(let id): return rows.map(\.id) == before.movedIDs(id)
		case .save(let draft):
			let candidates = rows.filter { row in
				if let savedID, savedID != row.id { return false }
				if draft.id != 0 { return draft.id == row.id }
				return !before.rows.contains { $0.id == row.id }
			}
			guard candidates.count == 1, var row = candidates.first else { return false }
			row.fields["id"] = draft.fields["id"]
			if kind == .delay && draft.id == 0 { row.fields["order"] = nil }
			if kind != .quality && row.tags == draft.tags { row.fields["tags"] = draft.fields["tags"] }
			return row == draft
		}
	}
}
