import Common
import CommonArrUI
import Foundation
import Observation
import RadarrAPI

extension FilterValue {
	// Preserve JSON types and compare the actual UTF-8 spelling, including nested keys.
	func matchesProviderValue(_ other: FilterValue) -> Bool {
		switch (self, other) {
		case let (.text(left), .text(right)):
			return left.utf8.elementsEqual(right.utf8)
		case let (.list(left), .list(right)):
			return left.elementsEqual(right) { $0.matchesProviderValue($1) }
		case let (.object(left), .object(right)):
			return left.count == right.count && left.allSatisfy { key, value in
				guard let index = right.index(forKey: key) else { return false }
				return key.utf8.elementsEqual(right[index].key.utf8) && value.matchesProviderValue(right[index].value)
			}
		default: return self == other
		}
	}
}

extension ProviderResource {
	nonisolated func matchesReview(_ other: ProviderResource) -> Bool {
		self == other && name.utf8.elementsEqual(other.name.utf8)
			&& self["fields"].matchesProviderValue(other["fields"])
			&& self["tags"].matchesProviderValue(other["tags"])
			&& self["implementation"].matchesProviderValue(other["implementation"])
			&& self["configContract"].matchesProviderValue(other["configContract"])
	}
}

extension ProviderChecks {
	enum Operation: Sendable { case test, all, categories }
	enum Problem: VisualError {
		case unavailable, stale, invalid, uncertain
		var systemName: String { "exclamationmark.triangle" }
		var title: String {
			switch self {
			case .unavailable: "Providers unavailable"
			case .stale: "Review providers again"
			case .invalid: "Check the provider settings"
			case .uncertain: "Result not confirmed"
			}
		}
		var subtitle: String {
			switch self {
			case .uncertain: "Radarr may have contacted the service. Nothing was retried. Refresh before another test."
			case .invalid: "Radarr rejected the configuration. Check required fields and credentials."
			default: "Refresh the list before testing. Refreshing discards local changes."
			}
		}
	}

	@Observable @MainActor final class Model {
		let session: RadarrSession
		let kind: ProviderKind
		let generation: UUID
		private var activity: RadarrSession.ActivityRevision?
		private(set) var rows: [ProviderResource] = []
		private(set) var original: ProviderResource?
		private(set) var draft: ProviderResource?
		private(set) var options: [FilterValue] = []
		private(set) var edits: [String: ProviderSecret] = [:]
		private(set) var busy = false
		private(set) var problem: Problem?
		private(set) var result: String?
		private var token = UUID()
		private(set) var selection = UUID()
		var advanced = false
		var authorizing = false

		init(session: RadarrSession, kind: ProviderKind) {
			self.session = session
			self.kind = kind
			generation = session.generation
		}

		var current: Bool { generation == session.generation && activity == session.activityRevision }
		var visible: [ProviderField] {
			(original?.fields ?? []).map { ProviderField(row: $0, selection: selection, notification: kind == .notification) }
				.filter { $0.shown && (advanced || $0.row["advanced"] != .flag(true)) }
				.sorted { (Int($0.row["order"].string) ?? 0) < (Int($1.row["order"].string) ?? 0) }
		}
		var ready: Bool { current && !busy && (problem == nil || problem == .invalid) }
		var canTest: Bool {
			guard ready, session.adminWrite == nil, let draft, let original,
				draft.fields.allSatisfy({ ProviderField(row: $0, selection: selection).valid }),
				!edits.values.contains(.replace("********")) else { return false }
			// Do not forward saved secrets to a newly entered endpoint, proxy or script.
			if original.id == 0 { return !draft.fields.contains { $0["value"] == .text("********") } }
			let fields = zip(original.fields, draft.fields)
			let stored = fields.contains { before, after in
				let field = ProviderField(row: before, selection: selection)
				guard field.sensitive, field.populated else { return false }
				guard let edit = edits[field.name] else { return true }
				return before.matchesProviderValue(after) || !after["value"].matchesProviderValue(.text(edit.input))
			}
			return !stored || !fields.contains { before, after in
				let field = ProviderField(row: before, selection: selection)
				guard !before.matchesProviderValue(after) else { return false }
				if field.credentialOnly && edits[field.name] != nil { return false }
				return kind != .indexer || !original.supportsCategories || field.name != "categories"
					|| field.sensitive || ProviderField(row: after, selection: selection).sensitive
			}
		}
		var authorizationURL: URL? {
			guard authorizing, ready, visible.contains(where: { $0.kind == "oauth" }),
				let root = URL(string: session.address, encodingInvalidCharacters: false) else { return nil }
			let path = kind == .notification ? "connect" : kind.rawValue + "s"
			return root.appending(path: "settings/" + path)
		}

		func select(_ id: Int?) {
			guard !busy else { return }
			begin(rows.first { $0.id == id })
		}

		func create(from template: ProviderResource) {
			guard ready, template["id"] == .null || template["id"] == .integer(0) else { return }
			begin(template)
			if kind != .notification && !(1...50).contains(Int(template["priority"].string) ?? 0) {
				draft?["priority"] = .integer(1)
			}
			if template["tags"] == .null { draft?["tags"] = .list([]) }
		}

		func change(_ key: String, _ value: FilterValue) {
			guard ready, let original, original.supports(key, kind: kind) || key == "name" || key == "tags"
				|| (key == "priority" && kind != .notification) else { return }
			draft?[key] = value
			result = nil
			problem = nil
		}

		private func begin(_ item: ProviderResource?) {
			selection = UUID()
			original = item
			draft = original
			advanced = false
			authorizing = false
			edits = [:]
			options = []
			result = nil
			if problem == .invalid { problem = nil }
		}

		private func owns(_ field: ProviderField) -> Bool {
			field.selection == selection && original?.fields.contains(field.row) == true
		}

		func secret(for field: ProviderField) -> ProviderSecret {
			guard owns(field) else { return .unchanged }
			return edits[field.name] ?? .unchanged
		}

		func edit(_ field: ProviderField, secret: ProviderSecret) {
			guard ready, owns(field), field.sensitive, field.supported else { return }
			edits[field.name] = secret == .unchanged ? nil : secret
			set(field, secret == .unchanged ? field.value : .text(secret.input))
		}

		func setTags(_ field: ProviderField, text: String) {
			guard field.kind == "tag", field.supported, !field.sensitive else { return }
			let tags = text.split(separator: ",", omittingEmptySubsequences: false)
			set(field, .list(text.isEmpty ? [] : tags.map { .text(String($0)) }))
		}

		func choices(for field: ProviderField) -> [FilterValue] {
			field.dynamicCategories ? options : field.row["selectOptions"].items
		}

		func choose(_ field: ProviderField, at index: Int) {
			let rows = choices(for: field)
			guard field.isChoice, field.supported, !field.sensitive, rows.indices.contains(index),
				let value = draft?.fields.first(where: { $0["name"] == .text(field.name) })?["value"] else { return }
			let option = rows[index]["value"]
			if case .list(let items) = value {
				set(field, .list(items.contains(option) ? items.filter { $0 != option } : items + [option]))
			} else {
				set(field, option)
			}
		}

		func set(_ field: ProviderField, _ value: FilterValue) {
			guard ready, owns(field) else { return }
			let name = field.name
			draft?.set(name, value)
			if name != "categories" { options = [] }
			result = nil
			problem = nil
		}

		func invalidate() { token = UUID(); authorizing = false; activity = nil }

		func load() async {
			guard !busy, !Task.isCancelled, generation == session.generation else { return }
			let ticket = token
			select(nil)
			busy = true
			defer { busy = false }
			let revision = session.activityRevision
			activity = nil
			problem = nil
			do {
				let fresh = try await session.withClient { [kind] in try await $0.providers(kind) }
				guard ticket == token, generation == session.generation, !Task.isCancelled else { return }
				guard revision == session.activityRevision else { problem = .stale; return }
				rows = fresh
				activity = revision
			} catch {
				guard ticket == token, generation == session.generation, !Task.isCancelled else { return }
				problem = revision == session.activityRevision ? .unavailable : .stale
			}
		}

		func run(_ operation: Operation, approved: ProviderResource? = nil) async {
			guard ready, session.adminWrite == nil, operation == .all || canTest else { return }
			if let approved, draft?.matchesReview(approved) != true { problem = .stale; return }
			let owner = UUID()
			session.adminWrite = owner
			defer { if session.adminWrite == owner { session.adminWrite = nil } }
			let reviewed = rows
			let ticket = token
			let item = approved ?? draft
			busy = true
			result = nil
			problem = nil
			defer { busy = false }
			do {
				let fresh = try await session.withClient { [kind] in try await $0.providers(kind) }
				guard ticket == token, generation == session.generation, !Task.isCancelled else { return }
				guard current, session.adminWrite == owner,
					reviewed.elementsEqual(fresh, by: { $0.matchesReview($1) }) else { problem = .stale; return }
				let outcome: (String, [FilterValue]) = try await session.withMutation(
					activity: activity, isCurrent: {
						self.token == ticket && self.current && self.session.adminWrite == owner
					},
					{ [kind] client in
					if operation == .all {
						let results = try await client.testAllProviders(kind)
						guard results.allSatisfy({ row in reviewed.contains { $0.id == row.id } }) else {
							throw RadarrWriteError.uncertain
						}
						let passed = results.filter(\.isValid).count
						return (results.isEmpty ? "No eligible providers" : "\(passed) of \(results.count) tests passed", [])
					}
					guard let item else { throw RadarrError.validation }
					if operation == .categories {
						let choices = try await client.providerCategories(item, kind: kind)
						return (choices.isEmpty ? "No categories available" : "Categories loaded", choices)
					}
					try await client.testProvider(item, kind: kind)
					return ("Test passed", [])
				})
				guard ticket == token, generation == session.generation else { return }
				guard current else { problem = .uncertain; return }
				result = outcome.0
				if operation == .categories { options = outcome.1 }
			} catch {
				guard ticket == token, generation == session.generation else { return }
				if error is RadarrWriteError { problem = .uncertain; return }
				guard !Task.isCancelled else { return }
				guard current else { problem = .stale; return }
				problem = error as? RadarrError == .validation ? .invalid : .unavailable
			}
		}
	}
}
