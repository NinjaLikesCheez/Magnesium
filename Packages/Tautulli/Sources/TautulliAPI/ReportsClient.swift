import Foundation

package enum ReportFailure: Error { case tooLarge, invalid }

package struct ReportSelection: Sendable, Equatable {
	package let section: Int
	package let kind: String
	package let fields: Set<String>

	package init(section: Int, kind: String, fields: Set<String>) {
		self.section = section
		self.kind = kind
		self.fields = fields
	}

	static let kinds = ["movie", "show", "artist"]
	static let allowed: Set<String> = ["title", "year", "studio", "contentRating", "duration", "originalTitle"]
	var names: String { fields.sorted().joined(separator: ",") }
}

package struct ReportJob: Sendable, Equatable {
	package let id: Int
	let selection: ReportSelection
}

package enum ReportStatus: Sendable, Equatable {
	case pending(Int, Int), ready(Int), failed
}

private struct ReportFields: Decodable, Sendable {
	struct Field: Decodable, Sendable { let field: String }
	enum CodingKeys: String, CodingKey { case metadataFields = "metadata_fields" }
	let metadataFields: [Field]
}

private struct ReportReceipt: Decodable, Sendable {
	enum CodingKeys: String, CodingKey { case exportID = "export_id" }
	let exportID: Int
}

private struct ReportTable: Decodable, Sendable {
	let data: [ReportRow]
}

private struct ReportRow: Decodable, Sendable {
	let id: Int?
	let section: Int?
	let kind: String?
	let names: String?
	let singleJSON: Bool
	let status: ReportStatus?

	init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		id = fields.integer("export_id")
		section = fields.integer("section_id")
		kind = fields["media_type"]
		names = fields["custom_fields"]
		let levels = ["metadata_level", "media_info_level", "thumb_level", "art_level"]
		let extras = ["logo_level", "squareArt_level", "theme_level"]
		singleJSON =
			fields["file_format"] == "json" && fields.flag("individual_files") == false
			&& levels.allSatisfy { fields.integer($0) == 0 }
			&& extras.allSatisfy { fields[$0] == nil || fields.integer($0) == 0 }
			&& fields["rating_key"] == nil && fields["user_id"] == nil
		switch fields["complete"] {
		case "-1": status = .failed
		case "0": status = .pending(fields.integer("exported_items") ?? 0, fields.integer("total_items") ?? 0)
		case "1" where fields.flag("exists") == true: status = .ready(fields.integer("file_size") ?? 0)
		default: status = nil
		}
	}
}

extension TautulliClient {
	package func reportLibraries(authorized: @MainActor () -> Bool) async throws -> [BrowserLibrary] {
		let rows: [BrowserLibrary] = try await request("get_libraries", authorized: authorized)
		let eligible = rows.filter { !$0.archived && ReportSelection.kinds.contains($0.kind) && (Int($0.id) ?? 0) > 0 }
		let sections = rows.compactMap { Int($0.id) }.filter { $0 > 0 }
		guard Set(sections).count == sections.count else { throw ReportFailure.invalid }
		return eligible
	}

	package func reportFields(kind: String, authorized: @MainActor () -> Bool) async throws -> Set<String> {
		guard ReportSelection.kinds.contains(kind) else { throw ReportFailure.invalid }
		let result: ReportFields = try await request(
			"get_export_fields", parameters: ["media_type": kind], authorized: authorized)
		return ReportSelection.allowed.intersection(result.metadataFields.map(\.field))
	}

	package func startReport(_ selection: ReportSelection, authorized: @MainActor () -> Bool) async throws -> ReportJob {
		guard selection.section > 0, ReportSelection.kinds.contains(selection.kind), !selection.fields.isEmpty,
			selection.fields.isSubset(of: ReportSelection.allowed)
		else { throw ReportFailure.invalid }
		let receipt: ReportReceipt = try await request(
			"export_metadata",
			parameters: [
				"section_id": String(selection.section), "file_format": "json", "custom_fields": selection.names,
				"metadata_level": "0", "media_info_level": "0", "thumb_level": "0", "art_level": "0",
				"individual_files": "0",
			], post: true, authorized: authorized)
		guard receipt.exportID > 0 else { throw ReportFailure.invalid }
		return ReportJob(id: receipt.exportID, selection: selection)
	}

	package func reportStatus(_ job: ReportJob, authorized: @MainActor () -> Bool) async throws -> ReportStatus {
		let table: ReportTable = try await request(
			"get_exports_table",
			parameters: [
				"section_id": String(job.selection.section), "length": "100", "order_dir": "desc",
				"order_column": "timestamp",
			], authorized: authorized)
		let matches = table.data.filter { $0.id == job.id }
		guard matches.count == 1, let row = matches.first, row.section == job.selection.section, let status = row.status
		else { throw ReportFailure.invalid }
		if status == .failed { return status }
		guard row.singleJSON, row.kind == job.selection.kind, row.names == job.selection.names
		else { throw ReportFailure.invalid }
		return status
	}

	package func reportPlays(authorized: @MainActor () -> Bool) async throws -> [Play] {
		let page: HistoryPage = try await request(
			"get_history", parameters: HistoryQuery().parameters(start: 0), authorized: authorized)
		return Array(page.rows.prefix(25))
	}
}
