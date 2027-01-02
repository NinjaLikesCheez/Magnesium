import Foundation
import Testing

@testable import TautulliAPI
@testable import TautulliUI

@MainActor @Suite struct DiagnosticsModelTests {
	@Test func staleCheckCannotReplaceNewerResult() async {
		let model = DiagnosticsView.Model<DiagnosticUpdate>()
		await model.load {
			await model.load { DiagnosticUpdate(available: false, release: nil) }
			return DiagnosticUpdate(available: true, release: "v3.0.0")
		}
		#expect(model.value?.available == false)
		if let received = model.received {
			#expect(!model.isExpired(at: received))
			#expect(model.isExpired(at: received.addingTimeInterval(3600)))
		} else {
			Issue.record("Expected a version check timestamp")
		}
		await model.load { throw TautulliError.unreachable }
		#expect(model.value == nil)
		#expect(model.problem == .api(.unreachable))
	}

	@Test func rotationReplacesPagesAndShareUsesVisibleRowsOnly() async {
		let model = DiagnosticsView.Model<[DiagnosticLine]>()
		let now = Date(timeIntervalSince1970: 10000)
		let recent = DiagnosticLine(date: now, level: .warning)
		let old = DiagnosticLine(date: now.addingTimeInterval(-4000), level: .warning)
		let other = DiagnosticLine(date: now, level: .info)
		await model.load { Array(repeating: old, count: 40) }
		model.page = 1
		await model.load { [recent, old, other] }
		#expect(model.page == 0)
		let rows = model.lines(level: .warning, since: now.addingTimeInterval(-3600))
		#expect(rows.map(\.date) == [now])
		let shared = DiagnosticsView.share(rows, service: .plex)
		#expect(shared.contains("WARNING"))
		#expect(!shared.contains("INFO"))
	}

	@Test func deliveryFiltersKeepDistinctRetries() {
		let now = Date(timeIntervalSince1970: 10000)
		let rows = (1...5).map { index in
			DiagnosticAttempt(
				id: index, agentID: index == 3 ? 9 : 2, date: index == 4 ? .distantPast : now, success: index == 5)
		}
		let filtered = DiagnosticsView.filtered(rows, agent: 2, since: now, failuresOnly: true)
		#expect(filtered.map(\.id) == [1, 2])
	}
}
