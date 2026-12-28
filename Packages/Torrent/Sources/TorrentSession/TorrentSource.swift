import Foundation

/// Local files are only accepted from the document picker, never from pasted text.
public enum TorrentSource: Equatable, Sendable {
	case magnet(URL)
	case web(URL)
	case file(URL)

	public init?(link: String) {
		let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
		guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return nil }
		switch scheme {
		case "magnet":
			guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
				items.contains(where: { $0.name == "xt" && $0.value?.lowercased().hasPrefix("urn:") == true })
			else { return nil }
			self = .magnet(url)
		case "http", "https":
			guard let host = url.host, !host.isEmpty else { return nil }
			self = .web(url)
		default:
			return nil
		}
	}
}
