import Foundation
import SonarrAPI
import Testing

@Test func updatesRespectPackaging() throws {
	for kind in ["docker", "apt", "builtIn"] {
		let value = Wire.map([
			"version": .text("4"), "isDocker": .flag(kind == "docker"), "packageUpdateMechanism": .text(kind),
		])
		let host = try JSONDecoder().decode(HostStatus.self, from: JSONEncoder().encode(value))
		#expect(host.supportsUpdates("builtIn") == (kind == "builtIn"))
		#expect(!host.supportsUpdates("external"))
	}
}
