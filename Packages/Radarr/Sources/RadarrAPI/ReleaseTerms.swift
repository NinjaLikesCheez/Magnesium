import Foundation

extension ReleasePolicy {
	static let newTerms = Self([
		"name": .text(""), "enabled": .flag(true), "indexerId": .integer(0), "required": .list([]),
		"ignored": .list([]), "tags": .list([]),
	])

	package subscript(terms key: String) -> [String] {
		get {
			list(key).compactMap {
				guard case .text(let term) = $0 else { return nil }
				return term
			}
		}
		set { fields[key] = .list(newValue.map(FilterValue.text)) }
	}

	func exactTerms(_ other: Self) -> Bool {
		["required", "ignored"].allSatisfy { key in
			self[terms: key].elementsEqual(other[terms: key]) { $0.utf8.elementsEqual($1.utf8) }
		}
	}

	private static func validTerm(_ term: String) -> Bool {
		guard term.contains(where: { !$0.isWhitespace }) else { return false }
		guard term.first == "/" else { return true }
		let suffix = term.dropFirst()
		guard let end = suffix.lastIndex(of: "/"), end != suffix.startIndex,
			suffix[suffix.index(after: end)...].allSatisfy({ "imsxn".contains($0) }) else { return false }
		// Check syntax without executing the expression. Radarr uses .NET, not ICU.
		return (try? NSRegularExpression(pattern: String(suffix[..<end]))) != nil
	}

	func termsIssue(indexers: [Int]) -> String? {
		guard let id = integer("indexerId"), id == 0 || indexers.contains(id) else {
			return "This indexer is unavailable. Select another indexer or explicitly choose all."
		}
		let required = self[terms: "required"]
		let ignored = self[terms: "ignored"]
		guard !(required + ignored).isEmpty else { return "Add a required or ignored term." }
		guard (required + ignored).allSatisfy(Self.validTerm) else {
			return "Remove empty terms and check /expression/ syntax and modifiers (i, m, s, x, n)."
		}
		let keys = (required + ignored).map { $0.hasPrefix("/") ? $0 : $0.lowercased() }
		if Set(keys).count != keys.count { return "Remove repeated or conflicting terms." }
		return nil
	}
}
