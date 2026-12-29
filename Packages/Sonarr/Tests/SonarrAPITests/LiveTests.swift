import SonarrAPI
import Testing

@Test func burstsCoalesce() throws {
	let frame = #"{"target":"receiveMessage","arguments":[{"name":"episodeFile"},{"name":"queue"}]}"# + "\u{1e}"
	#expect(try LiveHints.parse(frame + frame) == [.library, .activity])
	#expect(try LiveHints.parse("{}") == .all)
	#expect(try LiveHints.parse(#"{"type":6}"#).isEmpty)
}
