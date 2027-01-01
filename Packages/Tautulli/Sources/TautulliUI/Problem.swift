import Common
import TautulliAPI

enum Problem: VisualError, Identifiable, Hashable {
	case invalidConnection, tls, http(Int), proxy, rejected, malformed, unreachable, plexOffline, storage

	init(_ error: any Error) {
		if let problem = error as? Problem {
			self = problem
			return
		}
		switch error as? TautulliError {
		case .invalidConnection: self = .invalidConnection
		case .tls: self = .tls
		case .http(let status): self = .http(status)
		case .proxy: self = .proxy
		case .rejected: self = .rejected
		case .malformed: self = .malformed
		case .unreachable: self = .unreachable
		case .plexOffline: self = .plexOffline
		default: self = error is KeychainError ? .storage : .unreachable
		}
	}

	var id: Self { self }
	var title: String { self == .plexOffline ? "Plex Offline" : "Tautulli Connection" }
	var systemName: String { "exclamationmark.triangle" }
	var subtitle: String {
		switch self {
		case .invalidConnection: "Check the server URL, API key and custom headers. A new URL requires a new key."
		case .tls: "Check the server certificate and the hostname in the HTTPS address."
		case .http(let status): "The server returned HTTP \(status). Check the address and base path."
		case .proxy: "Check your reverse proxy address and authentication headers."
		case .rejected: "Check that the API is enabled and the API key is correct."
		case .malformed: "Unexpected response. Check that the address points to Tautulli."
		case .unreachable: "Could not reach Tautulli. Check your connection and try again."
		case .plexOffline: "Tautulli is connected but cannot reach Plex."
		case .storage: "Could not access the saved connection. Unlock your device and try again."
		}
	}
}
