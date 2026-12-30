import CommonArrUI
import SwiftUI
import Testing

@Suite struct ActivityPresentationTests {
	@Test func incompleteAndInconsistentTransfers() {
		let values = [
			ActivityBytes(total: 100, remaining: 45), ActivityBytes(total: 100, remaining: nil),
			ActivityBytes(total: 0, remaining: 0), ActivityBytes(total: 100, remaining: 120),
			ActivityBytes(total: 100, remaining: -1), ActivityBytes(total: nil, remaining: 0),
			ActivityBytes(total: .greatestFiniteMagnitude, remaining: 0),
		]
		#expect(values.map(\.completed) == [55, nil, nil, 0, 100, nil, nil])
		#expect(values.map(\.total) == [100, 100, nil, 100, 100, nil, nil])
	}

	@Test @MainActor func acceptsIndependentArtworkAndContent() {
		let row = ActivityRow(title: "Harbor", subtitle: nil) { Color.blue } content: { Text("Waiting") }
		_ = row.body
		_ = ActivityHeader(title: "Harbor", facts: []) { Color.black } poster: { Color.blue }.body
		_ = ActivityFilters(value: .constant(false), baseline: true) { Toggle("Only warnings", isOn: $0) }.body
	}
}
