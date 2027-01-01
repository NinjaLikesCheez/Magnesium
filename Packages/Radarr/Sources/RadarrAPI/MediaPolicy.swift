import Foundation

/// PUT replaces the singleton. Keep the entire wire document, not just the controls we render.
package struct MediaPolicy: Sendable, Equatable, CustomStringConvertible {
	package enum Kind: String, CaseIterable, Sendable {
		case naming, management = "mediamanagement", web = "ui"
		var path: String { "config/" + rawValue }
	}

	package enum Field: String, CaseIterable, Sendable {
		case renameMovies, replaceIllegalCharacters, colonReplacementFormat, standardMovieFormat, movieFolderFormat
		case autoUnmonitorPreviouslyDownloadedMovies, recycleBin, recycleBinCleanupDays, downloadPropersAndRepacks
		case createEmptyMovieFolders, deleteEmptyFolders, fileDate, rescanAfterRefresh, autoRenameFolders
		case setPermissionsLinux, chmodFolder, chownGroup, skipFreeSpaceCheckWhenImporting, minimumFreeSpaceWhenImporting
		case copyUsingHardlinks, useScriptImport, scriptImportPath, importExtraFiles, extraFileExtensions, enableMediaInfo
		case firstDayOfWeek, calendarWeekColumnHeader, movieRuntimeFormat, shortDateFormat, longDateFormat, timeFormat
		case showRelativeDates, enableColorImpairedMode, movieInfoLanguage, uiLanguage, theme

		package var choices: [String]? {
			switch self {
			case .rescanAfterRefresh: ["always", "afterManual", "never"]
			case .fileDate: ["none", "cinemas", "release"]
			case .downloadPropersAndRepacks: ["preferAndUpgrade", "doNotUpgrade", "doNotPrefer"]
			case .firstDayOfWeek: ["0", "1"]
			case .calendarWeekColumnHeader: ["ddd M/D", "ddd MM/DD", "ddd D/M", "ddd DD/MM"]
			case .shortDateFormat: ["MMM D YYYY", "DD MMM YYYY", "MM/D/YYYY", "MM/DD/YYYY", "DD/MM/YYYY", "YYYY-MM-DD"]
			case .longDateFormat: ["dddd, MMMM D YYYY", "dddd, D MMMM YYYY"]
			case .timeFormat: ["h(:mm)a", "HH:mm"]
			case .movieRuntimeFormat: ["hoursMinutes", "minutes"]
			case .theme: ["auto", "light", "dark"]
			case .colonReplacementFormat: ["delete", "dash", "spaceDash", "spaceDashSpace", "smart"]
			default: nil
			}
		}

		var kind: Kind {
			switch self {
			case .renameMovies, .replaceIllegalCharacters, .colonReplacementFormat, .standardMovieFormat, .movieFolderFormat:
				.naming
			case .firstDayOfWeek, .calendarWeekColumnHeader, .movieRuntimeFormat, .shortDateFormat, .longDateFormat,
				.timeFormat, .showRelativeDates, .enableColorImpairedMode, .movieInfoLanguage, .uiLanguage, .theme:
				.web
			default: .management
			}
		}

		func accepts(_ value: FilterValue?) -> Bool {
			switch self {
			case .movieInfoLanguage, .uiLanguage, .firstDayOfWeek, .minimumFreeSpaceWhenImporting, .recycleBinCleanupDays:
				if case .integer(let number) = value { return Int32(exactly: number) != nil }
			case .standardMovieFormat, .movieFolderFormat, .recycleBin, .chmodFolder, .chownGroup, .scriptImportPath,
				.extraFileExtensions, .calendarWeekColumnHeader, .shortDateFormat, .longDateFormat, .timeFormat, .theme:
				if case .text = value { return true }
				return value == nil || value == .null
			case .colonReplacementFormat, .fileDate, .rescanAfterRefresh, .downloadPropersAndRepacks, .movieRuntimeFormat:
				if case .text = value { return true }
			default:
				if case .flag = value { return true }
			}
			return false
		}
	}

	package struct Language: Decodable, Equatable, Identifiable, Sendable {
		package let id: Int
		package let name: String
	}

	package enum Invalid: Error { case permission, path, space, days, format, choice, extensions }
	package var description: String { "MediaPolicy(redacted)" }
	package let kind: Kind
	package let languages: [Language]
	package let windows: Bool
	let id: Int
	fileprivate var document: [String: FilterValue]

	package static func == (lhs: Self, rhs: Self) -> Bool {
		guard lhs.kind == rhs.kind, lhs.windows == rhs.windows, lhs.languages == rhs.languages else { return false }
		// String equality alone overlooks changes in server path or template normalization.
		let encoder = JSONEncoder()
		encoder.outputFormatting = .sortedKeys
		guard let original = try? encoder.encode(lhs.document) else { return false }
		return original == (try? encoder.encode(rhs.document))
	}

	package func value(_ field: Field) -> String {
		if case .flag(let enabled) = document[field.rawValue] { return String(enabled) }
		return document[field.rawValue]?.string ?? ""
	}

	package func languages(for field: Field) -> [Language] {
		languages.filter { $0.id > 0 || (field == .movieInfoLanguage && $0.id == -2) }
	}

	package func applying(_ edits: [Field: String]) throws -> Self {
		var draft = self
		for (field, text) in edits {
			guard field.kind == kind, text.rangeOfCharacter(from: .controlCharacters) == nil else { throw Invalid.choice }
			if value(field).utf8.elementsEqual(text.utf8) { continue }
			if let choices = field.choices, !choices.contains(text) { throw Invalid.choice }
			let key = field.rawValue
			switch document[key] {
			case .flag:
				guard let flag = Bool(text) else { throw Invalid.choice }
				draft.document[key] = .flag(flag)
			case .integer:
				guard let number = Int32(text), number >= 0 || field == .movieInfoLanguage else {
					if field == .minimumFreeSpaceWhenImporting { throw Invalid.space }
					if field == .recycleBinCleanupDays { throw Invalid.days }
					throw Invalid.choice
				}
				if field == .movieInfoLanguage || field == .uiLanguage {
					guard languages(for: field).contains(where: { $0.id == Int(number) }) else { throw Invalid.choice }
				}
				draft.document[key] = .integer(Int(number))
			default: draft.document[key] = .text(text)
			}
		}
		if kind == .management { try draft.validateManagement(changes: Set(edits.keys)) }
		if kind == .naming { try draft.validateNaming() }
		return draft
	}

	private func validateManagement(changes: Set<Field>) throws {
		guard let minimum = Int32(value(.minimumFreeSpaceWhenImporting)), minimum >= 100 else { throw Invalid.space }
		guard let days = Int32(value(.recycleBinCleanupDays)), days >= 0 else { throw Invalid.days }
		if changes.contains(.recycleBin), !value(.recycleBin).isEmpty, !validPath(value(.recycleBin)) {
			throw Invalid.path
		}
		if value(.useScriptImport) == "true" || changes.contains(.scriptImportPath) {
			guard validPath(value(.scriptImportPath)) else { throw Invalid.path }
		}
		if windows && !changes.isDisjoint(with: [.setPermissionsLinux, .chmodFolder, .chownGroup]) {
			throw Invalid.permission
		}
		if !windows && (value(.setPermissionsLinux) == "true" || changes.contains(.chmodFolder)) {
			let mask = value(.chmodFolder)
			guard mask.count == 3 || (mask.count == 4 && mask.first == "0"), mask.utf8.allSatisfy({ (48...55).contains($0) }),
				mask.suffix(3).first == "7" else { throw Invalid.permission }
		}
		if value(.importExtraFiles) == "true", value(.extraFileExtensions).trimmingCharacters(in: .whitespaces).isEmpty {
			throw Invalid.extensions
		}
	}

	private func validPath(_ path: String) -> Bool {
		guard path.validServerFolder, path == path.trimmingCharacters(in: .whitespaces),
			!(path.contains("/") && path.contains("\\")) else { return false }
		let parts = path.split { $0 == "/" || $0 == "\\" }
		if path.hasPrefix("\\\\") { return parts.count >= 3 }
		return path.hasPrefix("/") ? !windows && !parts.isEmpty : parts.count >= 2
	}
}

extension RadarrClient {
	package func mediaPolicy(_ kind: MediaPolicy.Kind) async throws -> MediaPolicy {
		let document: [String: FilterValue] = try await get(kind.path)
		guard case .integer(let id) = document["id"], validID(id), kind == .naming || id == 1,
			MediaPolicy.Field.allCases.allSatisfy({ $0.kind != kind || $0.accepts(document[$0.rawValue]) })
		else { throw RadarrError.invalidResponse }
		var languages: [MediaPolicy.Language] = []
		var windows = false
		if kind == .web {
			languages = try await get("language")
			guard Set(languages.map(\.id)).count == languages.count,
				languages.allSatisfy({ Int32(exactly: $0.id) != nil && !$0.name.isEmpty }) else {
				throw RadarrError.invalidResponse
			}
		} else if kind == .management {
			windows = try await systemStatus().isWindows == true
		}
		return MediaPolicy(kind: kind, languages: languages, windows: windows, id: id, document: document)
	}

	package func saveMediaPolicy(_ policy: MediaPolicy) async throws {
		// Both tagged controllers call Accepted(id), even though v6 OpenAPI advertises 200.
		let _: [String: FilterValue] = try await put("\(policy.kind.path)/\(policy.id)", body: policy.document,
			expectedStatus: 202)
	}
}
