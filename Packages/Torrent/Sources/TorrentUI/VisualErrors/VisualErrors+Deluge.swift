//
//  VisualErrors+Extensions.swift
//  Magnesium
//
//  Created by ninji on 22/09/2025.
//
import Common
import Deluge

// MARK: - Deluge errors
extension Deluge.ResponseError: FailureDescription {
	var title: String {
		switch self {
		case .message:
			"Deluge Error"
		case .unauthenticated:
			"Couldn't Authenticate"
		case .unconnected:
			"Daemon Unconnected"
		case .torrentAlreadyInSession:
			"Torrent Already Exists"
		case .unknown:
			"Unknown Error"
		case .unknownMethod:
			"Unknown Method"
		}
	}

	var systemName: String {
		switch self {
		case .message:
			"exclamationmark.triangle"
		case .unauthenticated:
			"lock.trianglebadge.exclamationmark"
		case .unconnected:
			"point.3.connected.trianglepath.dotted"
		case .torrentAlreadyInSession:
			"plus.square.on.square"
		case .unknown:
			"questionmark"
		case .unknownMethod:
			"questionmark.circle.dashed"
		}
	}

	var subtitle: String {
		switch self {
		case let .message(message):
			"\(message ?? "Unknown Error")"
		case .unauthenticated:
			"Please check your login details"
		case .unconnected:
			"Please connect the deluge daemon and try again"
		case .torrentAlreadyInSession:
			"Torrent already exists"
		case let .unknown(error):
			error.localizedDescription
		case .unknownMethod:
			"Please file feedback by shaking the device"
		}
	}
}

// MARK: - Request errors
extension RequestError: FailureDescription {
	var title: String {
		switch self {
		case .urlError:
			"URL Error"
		case .unknown:
			"Unknown Error"
		case .invalidRequest:
			"Invalid Request"
		}
	}

	var systemName: String {
		switch self {
		case .urlError:
			"network.slash"
		case .unknown, .invalidRequest:
			"questionmark"
		}
	}

	var subtitle: String {
		switch self {
		case let .urlError(error):
			error.localizedDescription
		case let .unknown(error):
			error.localizedDescription
		case let .invalidRequest(error):
			error.localizedDescription
		}
	}
}
