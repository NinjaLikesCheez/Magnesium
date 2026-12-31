import Foundation
import RadarrAPI

struct ProviderField: CustomStringConvertible {
	var description: String { "ProviderField(redacted)" }
	let row: FilterValue
	let selection: UUID
	var notification = false
	var name: String { row["name"].string }
	var title: String { row["label"].string.isEmpty ? name : row["label"].string }
	var kind: String { row["type"].string.lowercased() }
	var value: FilterValue { row["value"] }
	private var key: String { name.lowercased().filter(\.isLetter) }
	var credentialOnly: Bool {
		["password", "apikey", "token", "accesstoken", "refreshtoken", "secret", "passkey", "authkey", "username"]
			.contains(key)
	}

	var isChoice: Bool { ["select", "tagselect", "device"].contains(kind) }
	var dynamicCategories: Bool {
		name == "categories" && kind == "select" && row["selectOptionsProviderAction"] == .text("newznabCategories")
	}

	private func scalarOption(_ option: FilterValue) -> Bool {
		switch option {
		case .integer, .number, .flag: true
		case .text(let text): text != "********"
		default: false
		}
	}

	private var compound: Bool {
		// Only integer arrays qualify for the saved-credential category exception.
		if dynamicCategories {
			guard case .list(let items) = value else { return true }
			return !items.allSatisfy { if case .integer = $0 { return true }; return false }
		}
		switch value {
		case .object: return true
		case .list(let items):
			if kind == "tag" {
				return !items.allSatisfy { if case .text(let tag) = $0 { return tag != "********" }; return false }
			}
			let options = row["selectOptions"].items.map { $0["value"] }
			return !isChoice || options.isEmpty || !items.allSatisfy { scalarOption($0) && options.contains($0) }
		default: return false
		}
	}

	var sensitive: Bool {
		if notification && (kind == "url" || key.contains("url") || key.contains("webhook")) { return true }
		let privateKeys = ["password", "key", "token", "secret", "cookie", "credential", "auth", "header", "username"]
		if compound || ![.null, .text("normal"), .integer(0)].contains(row["privacy"])
			|| ["password", "oauth", "keyvaluelist"].contains(kind) || privateKeys.contains(where: key.contains)
			|| value == .text("********") { return true }
		// Unknown text and URL paths can themselves carry credentials, even with normal privacy.
		guard case .text(let text) = value, populated else { return false }
		if ["url", "baseurl", "host"].contains(key) {
			guard let parts = URLComponents(string: text) else { return true }
			return parts.user != nil || parts.password != nil || parts.query != nil || parts.fragment != nil
				|| text.contains("@") || (parts.path.contains("/") && parts.path != "/")
		}
		return !isChoice || !row["selectOptions"].items.contains { $0["value"] == value }
	}

	var populated: Bool {
		switch value {
		case .null: false
		case .text(let text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		case .list(let items): !items.isEmpty
		default: true
		}
	}

	var shown: Bool {
		switch row["hidden"] {
		case .null, .text("visible"), .text(""): true
		case .text("hiddenIfNotSet"): populated
		default: false
		}
	}

	var supported: Bool {
		guard !compound else { return false }
		if case .list = value, sensitive { return false }
		return switch kind {
		case "password", "textbox", "url", "path", "filepath", "number", "checkbox", "tag": true
		case "select", "tagselect", "device":
			dynamicCategories || (!row["selectOptions"].items.isEmpty
				&& row["selectOptions"].items.allSatisfy { scalarOption($0["value"]) })
		default: false
		}
	}

	var valid: Bool {
		if row["required"] == .flag(true) && (!supported || !populated) { return false }
		if kind == "number" && populated {
			if row["isFloat"] == .flag(true) { return Double(value.string)?.isFinite == true }
			return Int32(value.string) != nil
		}
		return true
	}
}
