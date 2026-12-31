import Foundation

package enum AdminLogKind: String, CaseIterable, Sendable {
	case application = "Application Logs"
	case update = "Update Logs"

	fileprivate var path: String { self == .update ? "log/file/update" : "log/file" }
}

package struct AdminLogFile: Sendable, Identifiable, Hashable {
	package static let limit = 2 * 1024 * 1024
	package let kind: AdminLogKind
	package let filename: String
	package let lastWriteTime: String?
	package var id: String { kind.path + "/" + filename }

	// The resource's numeric ID changes when logs rotate. Never follow its supplied URLs.
	fileprivate init?(kind: AdminLogKind, filename: String?, modified: String?) {
		guard let filename, (5...255).contains(filename.utf8.count), filename.hasSuffix(".txt"),
			!filename.contains(".."), !filename.hasPrefix("."),
			filename.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-.".contains($0)) })
		else { return nil }
		self.kind = kind
		self.filename = filename
		lastWriteTime = modified
	}
}

package struct AdminLogEvent: Decodable, Identifiable, Sendable {
	package enum Level: String, CaseIterable, Sendable {
		case all, debug, info, warn, error, fatal
	}

	package let id: Int
	package let time, level, logger, message, exception: String?
}

extension RadarrClient {
	package func events(page number: Int, level: AdminLogEvent.Level) async throws -> RadarrPage<AdminLogEvent> {
		var query = [URLQueryItem(name: "sortKey", value: "time"), URLQueryItem(name: "sortDirection", value: "descending")]
		if level != .all { query.append(URLQueryItem(name: "level", value: level.rawValue)) }
		let result: RadarrPage<AdminLogEvent> = try await page("log", page: number, pageSize: 50, query: query)
		guard result.page == number, result.pageSize == 50, result.totalRecords >= result.records.count,
			result.records.count <= 50, result.records.allSatisfy({ validID($0.id) }),
			Set(result.records.map(\.id)).count == result.records.count else { throw RadarrError.invalidResponse }
		return result
	}

	package func logFiles(_ kind: AdminLogKind) async throws -> [AdminLogFile] {
		struct Entry: Decodable { let filename, lastWriteTime: String? }
		let entries: [Entry] = try await get(kind.path)
		let files = entries.compactMap { AdminLogFile(kind: kind, filename: $0.filename, modified: $0.lastWriteTime) }
		guard Set(files.map(\.id)).count == files.count else { throw RadarrError.invalidResponse }
		return files
	}

	package func logContents(_ file: AdminLogFile) async throws -> String {
		let data = try await adminLogData(file.id, limit: AdminLogFile.limit)
		try Task.checkCancellation()
		guard data.count <= AdminLogFile.limit, !data.contains(0), let text = String(data: data, encoding: .utf8) else {
			throw RadarrError.invalidResponse
		}
		return text
	}
}

// Free text may contain paths, credentials and arbitrarily nested encodings. Export only
// counts keyed by these local constants. No source substring reaches the share sheet.
package enum AdminLogExport {
	private static let labels = ["Trace", "Debug", "Info", "Warn", "Error", "Fatal"]

	package static func counts(_ levels: [String]) -> String? {
		let totals = levels.reduce(into: [String: Int]()) { counts, level in counts[level, default: 0] += 1 }
		return render(totals)
	}

	private static func render(_ counts: [String: Int]) -> String? {
		let values = labels.compactMap { label in counts[label].map { "\(label): \($0)" } }
		return values.isEmpty ? nil : "Radarr log • " + values.joined(separator: ", ")
	}

	@concurrent package static func summary(_ text: String) async throws -> String? {
		try Task.checkCancellation()
		var totals = [String: Int]()
		for line in text.split(whereSeparator: \.isNewline) {
			try Task.checkCancellation()
			let parts = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
			guard parts.count == 3, let level = labels.first(where: { $0 == parts[1] }) else { continue }
			totals[level, default: 0] += 1
		}
		try Task.checkCancellation()
		return render(totals)
	}
}
