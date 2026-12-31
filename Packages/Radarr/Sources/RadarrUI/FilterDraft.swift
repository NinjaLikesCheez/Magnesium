import Foundation
import RadarrAPI

struct FilterDraft: Identifiable, Sendable {
	let id = UUID()
	let original: MovieFilter?
	var name: String
	var rows: [Row]

	init(_ original: MovieFilter?) {
		self.original = original
		name = original?.label ?? ""
		rows = original?.filters.compactMap(Row.init(rule:)) ?? [Row()]
	}

	var label: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
	var rules: [MovieRule]? {
		guard original?.supported != false, !rows.isEmpty else { return nil }
		let rules = rows.compactMap { MovieRule(field: $0.field, comparison: $0.comparison, input: $0.input) }
		return rules.count == rows.count ? rules : nil
	}

	func conflicts(with items: [MovieFilter]) -> Bool {
		items.contains {
			$0.id != original?.id
				&& $0.label.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(label) == .orderedSame
		}
	}

	struct Row: Identifiable, Sendable {
		let id = UUID()
		var field: MovieRule.Field
		var comparison: MovieRule.Comparison
		var input: String

		init(field: MovieRule.Field = .monitored) {
			self.field = field
			comparison = field.comparisons.first ?? .equal
			input = field == .monitored || field == .isAvailable ? "true" : ""
		}

		init?(rule: MovieRule) {
			guard let parts = rule.parts else { return nil }
			field = parts.field
			comparison = parts.comparison
			input = parts.input
		}

		func matches(_ movie: MovieSummary) -> Bool {
			switch field {
			case .monitored, .isAvailable:
				guard let flag = field == .monitored ? movie.monitored : movie.isAvailable else { return false }
				return comparison == .equal ? flag == Bool(input) : flag != Bool(input)
			case .title, .originalTitle:
				guard let text = field == .title ? movie.title : movie.originalTitle else { return false }
				switch comparison {
				case .equal: return text == input
				case .notEqual: return text != input
				case .contains: return text.lowercased().contains(input.lowercased())
				case .notContains: return !text.lowercased().contains(input.lowercased())
				case .startsWith: return text.lowercased().hasPrefix(input.lowercased())
				case .endsWith: return text.lowercased().hasSuffix(input.lowercased())
				default: return false
				}
			case .year:
				guard let year = movie.year, let target = Int(input) else { return false }
				switch comparison {
				case .equal: return year == target
				case .notEqual: return year != target
				case .greaterThan: return year > target
				case .greaterThanOrEqual: return year >= target
				case .lessThan: return year < target
				case .lessThanOrEqual: return year <= target
				default: return false
				}
			}
		}
	}
}
