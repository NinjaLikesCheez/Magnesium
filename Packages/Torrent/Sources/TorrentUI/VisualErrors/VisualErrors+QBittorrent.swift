//
//  VisualErrors+Extensions.swift
//  Magnesium
//
//  Created by ninji on 29/09/2025.
//
import Common
import QBittorrent

// MARK: - QBittorrent procotol extensions

// MARK: - QBittorrent Visual Errors
extension QBittorrent.ResponseError: FailureDescription {
	var title: String {
		switch self {
		case .message:
			"qBittorrent Error"
		case .unauthenticated:
			"Couldn't Authenticate"
		case .torrentAlreadyInSession:
			"Torrent Already Exists"
		case .unknown:
			"Unknown Error"
		case .conflict:
			"Conflict"
		case .fails:
			"Failed"
		}
	}

	var systemName: String {
		switch self {
		case .message:
			"exclamationmark.triangle"
		case .unauthenticated:
			"lock.trianglebadge.exclamationmark"
		case .torrentAlreadyInSession:
			"plus.square.on.square"
		case .unknown:
			"questionmark"
		case .conflict:
			"rectangle.on.rectangle.slash"
		case .fails:
			"nosign"
		}
	}

	var subtitle: String {
		switch self {
		case let .message(message):
			"\(message ?? "Unknown Error")"
		case .unauthenticated:
			"Please check your login details"
		case .torrentAlreadyInSession:
			"Torrent already exists"
		case let .unknown(error):
			error.localizedDescription
		case .conflict:
			"An unknown error occurred: 409 Conflict"
		case .fails:
			"Action failed. Please check and try again"
		}
	}
}
