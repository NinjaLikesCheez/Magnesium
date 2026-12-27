import Common
import Testing

@testable import Magnesium

@Test func diagnosticsOnlyUseKnownTags() {
	let context = ErrorReporting.Context(feature: .client, operation: .remove)
	#expect(context.diagnosticName == "Magnesium.client.remove")
}
