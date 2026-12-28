import Testing

@testable import TorrentUI

@Test func daemonFailuresHaveStableIdentity() {
	for failure in [
		TorrentClientError.deluge(.response(.unconnected)), .deluge(.response(.unknownMethod)),
		.qbittorrent(.response(.conflict)), .qbittorrent(.response(.fails)),
	] {
		let first = ClientFailure(failure)
		#expect(first == ClientFailure(failure))
		#expect(Set([first, ClientFailure(failure)]).count == 1)
	}
}
