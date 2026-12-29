import Foundation
import SonarrAPI
import Testing

@Test func bulkRespectsCapabilitiesAndOnlySendsChangedFields() throws {
	let item = Provider(.map(["id": .int(7), "supportsRss": .flag(true), "supportsSearch": .flag(false)]))
	let type = ProviderType.indexer
	let bytes = try type.bulkPayload([item], changes: ["enableRss": .flag(true)], delete: false)
	let fields = try JSONDecoder().decode(Wire.self, from: bytes)
	#expect(fields == .map(["ids": .list([.int(7)]), "enableRss": .flag(true)]))
	#expect(throws: Failure.invalidResponse) {
		try type.bulkPayload([item], changes: ["enableAutomaticSearch": .flag(true)], delete: false)
	}
}
