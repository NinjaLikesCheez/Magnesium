import SonarrAPI
import Testing

@Test func groupCutoffAndUnseenScores() {
	let score = Wire.map(["format": .int(7), "score": .int(-10)])
	var value = Wire.map(["formatItems": .list([score]), "upgradeAllowed": .flag(true), "cutoff": .int(1001)])
	#expect(!value.validCutoff)
	value["items"] = .list([.map(["id": .int(1001), "allowed": .flag(true)])])
	#expect(value.validCutoff)
	#expect(value.addingFormats([.map(["id": .int(8)])])["formatItems"].items.first == score)
}
