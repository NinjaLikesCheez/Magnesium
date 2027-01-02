import Foundation
import Testing

@testable import TautulliUI

@MainActor @Suite struct AnalyticsViewTests {
	@Test func orderingAndVisibilityStayLocal() throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let first = UUID()
		let model = AnalyticsView.Model(installationID: first, defaults: defaults)
		model.cards = [.platforms, .users]
		let restored = AnalyticsView.Model(installationID: first, defaults: defaults)
		#expect(restored.cards == [.platforms, .users])
		let other = AnalyticsView.Model(installationID: UUID(), defaults: defaults)
		#expect(other.cards.contains(.movies))
		restored.cards = []
		#expect(AnalyticsView.Model(installationID: first, defaults: defaults).cards.isEmpty)
	}
}
