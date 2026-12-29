import SonarrAPI
import SwiftUI

@MainActor @Observable final class ServerPages<Row: Decodable & Sendable & Identifiable> where Row.ID == Int {
	private(set) var rows: [Row] = []
	private(set) var total = 0
	private(set) var next: Int? = 1
	private(set) var loading = false
	var problem: Problem?
	private var revision = UUID()
	func load(reset: Bool, fetch: (Int) async throws -> Page<Row>) async {
		guard reset || (!loading && next != nil) else { return }
		let token = UUID()
		revision = token
		loading = true
		problem = nil
		if reset { next = 1; rows = []; total = 0 }
		defer { if token == revision { loading = false } }
		do {
			let page = try await fetch(next ?? 1)
			guard !Task.isCancelled, token == revision else { return }
			var seen = Set(rows.map(\.id))
			rows += page.records.filter { seen.insert($0.id).inserted }
			total = page.totalRecords
			next = page.pageSize > 0 && !page.records.isEmpty && page.page * page.pageSize < total ? page.page + 1 : nil
		} catch { if token == revision && !Task.isCancelled { problem = Problem(error) } }
	}
}
