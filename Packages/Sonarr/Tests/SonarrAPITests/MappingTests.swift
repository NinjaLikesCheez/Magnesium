import Foundation
import SonarrAPI
import Testing

@Test func preserveUNCAndOnlyRejectSameRemoteOnSameHost() throws {
	var mapping = PathMapping()
	mapping.host = "Home"
	mapping.remotePath = #"\\Server\Incoming\TV"#
	mapping.localPath = "/data/TV/"
	#expect(mapping.example(mapping.remotePath) == #"\\Server\Incoming\TV\Episode.mkv"#)
	#expect(mapping.example(mapping.localPath) == "/data/TV/Episode.mkv")
	let bytes = try JSONEncoder().encode(mapping)
	#expect(try JSONDecoder().decode(PathMapping.self, from: bytes) == mapping)
	var other = mapping
	other.id = 7
	other.host = "HOME"
	#expect(mapping.duplicate(in: [other]))
	other.host = "Away"
	#expect(!mapping.duplicate(in: [other]))
}
