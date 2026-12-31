import Foundation
import RadarrAPI

struct ProviderField {
	let row: FilterValue
	var name: String { row["name"].string }
	var title: String { row["label"].string.isEmpty ? name : row["label"].string }
	var kind: String { row["type"].string.lowercased() }
	var value: FilterValue { row["value"] }
	var sensitive: Bool {
		let key = name.lowercased().filter(\.isLetter)
		let privateKeys = ["password", "apikey", "token", "secret", "passkey", "cookie", "credential", "authkey"]
		return ![.null, .text("normal"), .integer(0)].contains(row["privacy"])
			|| ["password", "oauth"].contains(kind) || privateKeys.contains(where: key.contains)
			|| value == .text("********") || value.string.contains("://") && value.string.contains("@")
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
		switch kind {
		case "password", "textbox", "url", "path", "filepath", "number", "checkbox", "tag": true
		case "select", "tagselect", "device":
			!row["selectOptions"].items.isEmpty || row["selectOptionsProviderAction"] == .text("newznabCategories")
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
