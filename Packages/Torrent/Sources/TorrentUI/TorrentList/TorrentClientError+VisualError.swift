import CommonUI
import Observation
import SwiftUINavigation

public struct ClientFailure: VisualError, Identifiable {
	public var id: Self { self }
	public let title: String
	public let subtitle: String
	public let systemName: String

	init(_ error: TorrentClientError) {
		title = error.title
		subtitle = error.subtitle
		systemName = error.systemName
	}
}

extension TorrentClientError {
	public var title: String {
		switch self {
		case .removalFailed: return "Removal Incomplete"
		case .staleSelection: return "Selection Changed"
		case .nullImplementation:
			return "Null Implementation"
		case .invalidLinkAdded:
			return "Invalid Link"
		case let .deluge(delugeError):
			return delugeError.title
		case let .qbittorrent(qbitError):
			return qbitError.title
		}
	}

	public var systemName: String {
		switch self {
		case .removalFailed: return "trash.slash"
		case .staleSelection: return "arrow.triangle.2.circlepath"
		case .nullImplementation:
			return "exclamationmark.triangle"
		case .invalidLinkAdded:
			return "link"
		case let .deluge(delugeError):
			return delugeError.systemName
		case let .qbittorrent(qbitError):
			return qbitError.systemName
		}
	}

	public var subtitle: String {
		switch self {
		case let .removalFailed(ids): return "Could not remove \(ids.count) torrent(s). Check the server and try again."
		case .staleSelection: return "The selected server or torrent changed. Select the torrent again."
		case .nullImplementation:
			return "No torrent client implementation is configured."
		case .invalidLinkAdded:
			return "The provided link is not a valid magnet or .torrent URL."
		case let .deluge(delugeError):
			return delugeError.subtitle
		case let .qbittorrent(qbitError):
			return qbitError.subtitle
		}
	}
}
