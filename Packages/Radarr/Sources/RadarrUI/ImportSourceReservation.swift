import Foundation
import RadarrAPI

/// Conservative conflict keys only. Never rewrite a server path or use a folded key to authorize a write.
struct ImportSourceReservation {
	private let download: String?
	private let paths: [[String]?]

	init(downloadID: String?, paths: [String?]) {
		download = downloadID?.trimmingCharacters(in: .whitespacesAndNewlines)
			.folding(options: .caseInsensitive, locale: nil)
		self.paths = paths.map(Self.key)
	}

	init?(_ request: CommandRequest) {
		guard let scan = request.scan else { return nil }
		var paths = [scan.path]
		if case .manualImport(let review) = request {
			paths += review.files.map(\.path)
			paths += review.replacementPaths
		}
		self.init(downloadID: scan.downloadClientId, paths: paths)
	}

	private static func key(_ path: String?) -> [String]? {
		guard let path, path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
		let folded = path.folding(options: .caseInsensitive, locale: nil)
			.replacingOccurrences(of: "\\", with: "/")
		let parts = folded.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).map { String($0) }
		guard let root = parts.first, parts.count > 1,
			root.isEmpty || (root.count == 2 && root.last == ":"),
			!folded.hasPrefix("//"), parts.dropFirst().allSatisfy({
				!$0.hasSuffix(".") && !$0.hasSuffix(" ") && !$0.contains(":") && !$0.contains("~")
			}) else { return nil }
		return [root] + parts.dropFirst().filter { !$0.isEmpty }
	}

	func conflicts(with other: Self) -> Bool {
		if let download, download == other.download { return true }
		return paths.contains { lhs in
			other.paths.contains { rhs in
				guard let lhs, let rhs, lhs.first?.isEmpty == rhs.first?.isEmpty else { return true }
				return lhs.starts(with: rhs) || rhs.starts(with: lhs)
			}
		}
	}
}
