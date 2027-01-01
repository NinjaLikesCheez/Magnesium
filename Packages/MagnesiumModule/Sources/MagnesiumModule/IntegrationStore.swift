import SwiftUI

/// Stable identity belongs to the installation, independently of its position or display name.
@MainActor
@Observable
public final class Integration: Identifiable {
	public let id: UUID
	public let definition: ModuleDefinition
	public fileprivate(set) var name: String
	@ObservationIgnored private lazy var module = definition.make(id)

	fileprivate init(id: UUID, definition: ModuleDefinition, name: String) {
		self.id = id
		self.definition = definition
		self.name = name
	}

	public func root(menu: some View) -> AnyView {
		AnyView(module.root(name: name, menu: AnyView(menu)))
	}

	public func mediaDestination(for reference: MediaReference) -> AnyView? {
		module.mediaDestination(for: reference, name: name)
	}

	public var settings: AnyView { AnyView(module.settings) }
}

@MainActor
@Observable
public final class IntegrationStore {
	private static let key = "magnesium.integrations.v1"
	private let defaults: UserDefaults
	private let catalog: [ModuleDefinition]
	public private(set) var installed: [Integration] = []
	public private(set) var selected: Integration?

	public var available: [ModuleDefinition] {
		catalog.filter { definition in
			definition.allowsMultiple || !installed.contains { $0.definition.id == definition.id }
		}
	}

	public init(catalog: [ModuleDefinition], defaults: UserDefaults) {
		self.defaults = defaults
		self.catalog = catalog
		// Absence means an upgrade. An explicit empty list must stay empty, even with saved servers.
		guard let snapshot = defaults.dictionary(forKey: Self.key) else {
			for definition in catalog where definition.migrate() {
				install(UUID(), definition: definition, name: nil)
			}
			selected = installed.first
			save()
			return
		}

		for case let record as [String: String] in snapshot["items"] as? [Any] ?? [] {
			guard let id = record["id"].flatMap(UUID.init(uuidString:)),
				!installed.contains(where: { $0.id == id }),
				let definition = available.first(where: { $0.id == record["module"] })
			else { continue }
			install(id, definition: definition, name: record["name"])
		}
		selected = installed.first { $0.id.uuidString == snapshot["selected"] as? String } ?? installed.first
	}

	@discardableResult
	public func add(_ moduleID: String) -> Integration? {
		guard let definition = available.first(where: { $0.id == moduleID }) else { return nil }
		let integration = install(UUID(), definition: definition, name: nil)
		selected = integration
		save()
		return integration
	}

	public func select(_ id: UUID) {
		guard let integration = installed.first(where: { $0.id == id }), selected !== integration else { return }
		selected = integration
		save()
	}

	@discardableResult
	public func remove(_ id: UUID) -> Bool {
		guard let index = installed.firstIndex(where: { $0.id == id }) else { return false }
		do { try installed[index].definition.cleanup(id) } catch { return false }
		installed.remove(at: index)
		if selected?.id == id {
			selected = installed.first
		}
		save()
		return true
	}

	public func move(from offsets: IndexSet, to destination: Int) {
		guard !offsets.isEmpty, offsets.isSubset(of: IndexSet(installed.indices)),
			(0...installed.count).contains(destination)
		else { return }
		installed.move(fromOffsets: offsets, toOffset: destination)
		save()
	}

	public func canRename(_ id: UUID, to name: String) -> Bool {
		let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
		return !trimmed.isEmpty && installed.contains { $0.id == id }
			&& !installed.contains { $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
	}

	public func rename(_ id: UUID, to name: String) {
		guard canRename(id, to: name), let item = installed.first(where: { $0.id == id }) else { return }
		item.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
		save()
	}

	@discardableResult
	private func install(_ id: UUID, definition: ModuleDefinition, name: String?) -> Integration {
		var label = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		if label.isEmpty { label = definition.title }
		var suffix = 2
		while installed.contains(where: { $0.name.caseInsensitiveCompare(label) == .orderedSame }) {
			label = "\(definition.title) \(suffix)"
			suffix += 1
		}
		let integration = Integration(id: id, definition: definition, name: label)
		installed.append(integration)
		return integration
	}

	private func save() {
		// Only navigation metadata belongs here. Credentials live in the feature's Keychain.
		let items = installed.map { ["id": $0.id.uuidString, "module": $0.definition.id, "name": $0.name] }
		var snapshot: [String: Any] = ["items": items]
		snapshot["selected"] = selected?.id.uuidString
		defaults.set(snapshot, forKey: Self.key)
	}
}
