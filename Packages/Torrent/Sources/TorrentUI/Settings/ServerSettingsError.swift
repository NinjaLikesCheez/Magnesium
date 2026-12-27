import Common

public enum ServerSettingsError {
	case invalidState(message: String)
	case unableToAuthenticate
	case request(message: String)
	case response(message: String)
	case keychain(message: String)
	case unknown(message: String)
}

extension ServerSettingsError: VisualError, Identifiable {
	public var id: Self { self }

	public var title: String {
		switch self {
		case .invalidState:
			"Couldn't Add Server"
		case .unableToAuthenticate:
			"Couldn't Authenticate"
		case .request:
			"Request Error"
		case .response:
			"Response Error"
		case .keychain:
			"Couldn't Save Settings"
		case .unknown:
			"Unknown Error Occurred"
		}
	}

	public var systemName: String {
		switch self {
		case .invalidState:
			"nosign"
		case .unableToAuthenticate:
			"server.rack"
		case .request:
			"network.slash"
		case .response:
			"network.slash"
		case .unknown:
			"questionmark"
		case .keychain:
			"person.badge.key"
		}
	}

	public var subtitle: String {
		switch self {
		case let .invalidState(message), let .request(message), let .response(message), let .keychain(message),
			let .unknown(message):
			message
		case .unableToAuthenticate:
			"Please check your settings and try again"
		}
	}
}
