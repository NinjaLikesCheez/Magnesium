import Foundation
import SonarrAPI
import Testing

@Test func rotationDoesNotSendCredentialsInBody() throws {
	let body = try JSONEncoder().encode(SearchCommand.resetServerKey)
	#expect(try JSONDecoder().decode(Wire.self, from: body) == .map(["name": .text("ResetApiKey")]))
}
