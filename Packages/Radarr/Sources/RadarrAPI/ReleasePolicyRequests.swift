import Foundation

extension ReleasePolicy {
	private var hasTags: Bool {
		guard case .list(let values) = fields["tags"] else { return false }
		return values.count == tags.count && tags.allSatisfy(validID)
	}

	func readable(_ kind: ReleasePolicyKind) -> Bool {
		switch kind {
		case .quality:
			return readableQuality && hasFlag("upgradeAllowed") && languageID != Int.min
				&& ["cutoff", "minFormatScore", "cutoffFormatScore", "minUpgradeFormatScore"].allSatisfy { integer($0) != nil }
				&& formats.allSatisfy { $0.integer("score") != nil }
		case .delay:
			return hasTags && integer("order") != nil && (id == 1) == tags.isEmpty
				&& ["enableTorrent", "enableUsenet", "bypassIfHighestQuality", "bypassIfAboveCustomFormatScore"].allSatisfy(hasFlag)
				&& ["usenetDelay", "torrentDelay", "minimumCustomFormatScore"].allSatisfy { integer($0) != nil }
		case .terms:
			return hasTags && hasFlag("enabled") && integer("indexerId") != nil
				&& ["required", "ignored"].allSatisfy { fields[$0] == .list(self[terms: $0].map(FilterValue.text)) }
		}
	}
}

extension RadarrClient {
	// QualityProfileService checks all three references on delete. Read just the
	// foreign key; provider settings and movie details do not belong in this draft.
	package func qualityPolicyInUse(_ id: Int) async throws -> Bool {
		struct Reference: Decodable, Sendable { let qualityProfileId: Int }
		for path in ["importlist", "collection", "movie"] {
			let references: [Reference] = try await get(path)
			if references.contains(where: { $0.qualityProfileId == id }) { return true }
		}
		return false
	}

	package func releasePolicies(_ kind: ReleasePolicyKind) async throws -> ReleasePolicyCatalog {
		var rows: [ReleasePolicy] = try await get(kind.rawValue)
		guard rows.allSatisfy({ validID($0.id) && $0.readable(kind) }), Set(rows.map(\.id)).count == rows.count
		else { throw RadarrError.invalidResponse }
		var choices: [ReleasePolicyCatalog.Choice] = []
		var tags: [MovieAddChoices.Tag] = []
		let template: ReleasePolicy
		switch kind {
		case .quality:
			var schema: ReleasePolicy = try await get("qualityprofile/schema")
			guard schema.id == 0, schema.readable(.quality), !schema.items.isEmpty else { throw RadarrError.invalidResponse }
			schema.fields["id"] = nil
			template = schema
			choices = try await get("language")
			guard !choices.isEmpty else { throw RadarrError.invalidResponse }
		case .delay:
			template = .newDelay
			rows.sort { $0[int: "order"] < $1[int: "order"] }
			guard rows.last?.id == 1, Set(rows.map { $0[int: "order"] }).count == rows.count
			else { throw RadarrError.invalidResponse }
		case .terms:
			template = .newTerms
			// Never retain or write provider configuration from the indexer response.
			choices = try await get("indexer")
			guard choices.allSatisfy({ validID($0.id) }) else { throw RadarrError.invalidResponse }
		}
		if kind != .quality { tags = try await get("tag") }
		guard tags.allSatisfy({ validID($0.id) }), Set(tags.map(\.id)).count == tags.count,
			Set(choices.map(\.id)).count == choices.count else { throw RadarrError.invalidResponse }
		if kind != .delay { rows.sort { $0.id < $1.id } }
		return ReleasePolicyCatalog(kind: kind, rows: rows, template: template,
			choices: choices.sorted { $0.name < $1.name }, tags: tags.sorted { $0.id < $1.id })
	}

	package func applyPolicy(_ change: ReleasePolicyChange, from catalog: ReleasePolicyCatalog) async throws -> Int? {
		guard catalog.allows(change) else { throw RadarrError.validation }
		let path = catalog.kind.rawValue
		switch change {
		case .save(let draft):
			let saved: ReleasePolicy
			if draft.id == 0 {
				saved = try await post(path, body: draft, expectedStatus: 201)
				guard validID(saved.id), !catalog.rows.contains(where: { $0.id == saved.id }) else {
					throw RadarrWriteError.uncertain
				}
			} else {
				saved = try await put("\(path)/\(draft.id)", body: draft, expectedStatus: 202)
				guard saved.id == draft.id else { throw RadarrWriteError.uncertain }
			}
			return saved.id
		case .delete(let id): try await delete("\(path)/\(id)", expectedStatus: 200)
		case .raise(let id):
			let expected = catalog.movedIDs(id)
			let after = expected.prefix { $0 != id }.last
			let query = after.map { [URLQueryItem(name: "after", value: String($0))] } ?? []
			let returned: [ReleasePolicy] = try await put(
				"delayprofile/reorder/\(id)", query: query, body: [String: Int](), expectedStatus: 200)
			guard returned.sorted(by: { $0[int: "order"] < $1[int: "order"] }).map(\.id) == expected else {
				throw RadarrWriteError.uncertain
			}
		}
		return nil
	}
}
