import Foundation
import Testing
import TorrentSession

@Test func distinguishPastedLinksFromLocalFiles() throws {
	let web = try #require(URL(string: "https://example.org/a%20b.torrent?token=123"))
	let magnet = try #require(URL(string: "magnet:?xt=urn:btih:test"))
	#expect(TorrentSource(link: web.absoluteString) == .web(web))
	#expect(TorrentSource(link: magnet.absoluteString) == .magnet(magnet))
	for invalid in ["magnet:", "/tmp/a.torrent", "file:///tmp/a.torrent", "ftp://example.org/file", "https://"] {
		#expect(TorrentSource(link: invalid) == nil)
	}
}

@Test func pathsUseRemoteFolderConventions() {
	let file = StandardTorrentFile(index: 0, name: "item", size: 2, progress: 0, priority: .normal, path: "sub/item")
	#expect(file.fullPath(in: "/data/") == "/data/sub/item")
	#expect(file.fullPath(in: "D:\\data") == "D:\\data\\sub\\item")
}
