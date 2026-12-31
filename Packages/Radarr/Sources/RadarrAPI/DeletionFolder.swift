import Foundation

/// Remote paths only. Never resolve a Radarr path against the device's filesystem.
struct DeletionFolder {
	fileprivate enum Style { case posix, windows }
	fileprivate let style: Style
	private let components: [String]
	fileprivate let key: [String]

	init?(_ path: String?) {
		guard let path, path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
		let parts: [String]
		let slash = path.unicodeScalars.contains("/")
		let backslash = path.unicodeScalars.contains("\\")
		if path.hasPrefix("/"), !backslash {
			style = .posix
			parts = Self.split(path, separator: "/")
		} else {
			// Accept absolute drive paths, not relative, UNC, device or mixed-separator paths.
			guard let drive = path.first, drive.isASCII, drive.isLetter,
				path.hasPrefix("\(drive):\\") || path.hasPrefix("\(drive):/"),
				slash != backslash
			else { return nil }
			style = .windows
			parts = Self.split(path, separator: slash ? "/" : "\\")
			guard parts.dropFirst().allSatisfy({ $0.rangeOfCharacter(from: Self.invalidWindows) == nil }) else {
				return nil
			}
		}
		guard parts.count <= 256, parts.dropFirst().allSatisfy({
			!$0.isEmpty && !$0.hasSuffix(".") && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
		}) else { return nil }
		components = parts
		key = parts.map { $0.folding(options: .caseInsensitive, locale: nil) }
	}

	private static let invalidWindows = CharacterSet(charactersIn: "<>:\"|?*~")

	private static func split(_ path: String, separator: Unicode.Scalar) -> [String] {
		// One trailing separator is harmless. Preserve interior empty components to reject them.
		let scalars = path.unicodeScalars.dropLast(path.unicodeScalars.last == separator ? 1 : 0)
		return scalars.split(separator: separator, omittingEmptySubsequences: false).map { String($0) }
	}

	func isStrictChild(of root: Self) -> Bool {
		// Case folding can veto a deletion, but never establish ownership on a case-sensitive server.
		components.count > root.components.count
			&& components.starts(with: root.components, by: { $0.utf8.elementsEqual($1.utf8) })
	}

	struct Index {
		private var folders = Set<[String]>()
		private var shared = Set<[String]>()
		private var parents = Set<[String]>()

		mutating func insert(_ folder: DeletionFolder) {
			if !folders.insert(folder.key).inserted { shared.insert(folder.key) }
			for depth in folder.key.indices.dropFirst() { parents.insert(Array(folder.key.prefix(depth))) }
		}

		// Unlike library rows, a deletion target isn't itself indexed among pending imports.
		func disjoint(from folder: DeletionFolder) -> Bool {
			!folders.contains(folder.key) && isolated(folder)
		}

		func isolated(_ folder: DeletionFolder) -> Bool {
			!shared.contains(folder.key) && !parents.contains(folder.key)
				&& !folder.key.indices.dropFirst().contains { folders.contains(Array(folder.key.prefix($0))) }
		}
	}
}

extension MovieSummary {
	package static func isolatedFromImports(_ movies: [Self], paths: some Collection<Data>) -> Bool {
		guard !paths.isEmpty, let first = movies.first else { return true }
		guard let style = first.deletionFolder?.style else { return false }
		var index = DeletionFolder.Index()
		for path in paths {
			guard let folder = DeletionFolder(String(data: path, encoding: .utf8)), folder.style == style else {
				return false
			}
			index.insert(folder)
		}
		return movies.allSatisfy { movie in
			guard let folder = movie.deletionFolder, folder.style == style else { return false }
			return index.disjoint(from: folder)
		}
	}

	static func validateDeletion(_ ids: Set<Int>, library: [MovieSummary], roots: [RootFolder]) throws {
		let configured = try roots.map { root in
			guard let folder = DeletionFolder(root.path) else { throw RadarrError.validation }
			return folder
		}
		// A slash-rooted path can resolve on the current Windows drive, hiding an overlap.
		guard let style = configured.first?.style, configured.allSatisfy({ $0.style == style }) else {
			throw RadarrError.validation
		}
		var index = DeletionFolder.Index()
		var targets: [DeletionFolder] = []
		for movie in library {
			guard let folder = movie.deletionFolder, folder.style == style else { throw RadarrError.validation }
			index.insert(folder)
			if ids.contains(movie.id) { targets.append(folder) }
		}
		guard targets.count == ids.count, Set(configured.map(\.key)).count == configured.count else {
			throw RadarrError.validation
		}
		for target in targets {
			let owners = configured.indices.filter { target.key.starts(with: configured[$0].key) }
			guard index.isolated(target), owners.count == 1, let owner = owners.first,
				roots[owner].accessible, target.isStrictChild(of: configured[owner]),
				!configured.contains(where: { $0.key.starts(with: target.key) })
			else { throw RadarrError.validation }
		}
	}
}
