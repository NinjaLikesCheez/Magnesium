//
//  VisualErrors+ClientError.swift
//  Torrent
//
//  Created by ninji on 29/09/2025.
//
import APIClient
import Common
import Foundation

extension ClientError: FailureDescription where ResponseError: FailureDescription {
	var title: String {
		switch self {
		case .encoding:
			"Failed to Encode"
		case .decoding:
			"Failed to Decode"
		case let .request(error):
			error.title
		case let .response(error):
			error.title
		}
	}

	var systemName: String {
		switch self {
		case .encoding:
			"gear.badge.xmark"
		case .decoding:
			"gear.badge.xmark"
		case .request:
			"network.slash"
		case .response:
			"network.slash"
		}
	}

	var subtitle: String {
		switch self {
		case let .encoding(error):
			error.localizedDescription
		case let .decoding(error):
			error.localizedDescription
		case let .request(error):
			error.subtitle
		case let .response(error):
			error.subtitle
		}
	}
}

protocol FailureDescription {
	var title: String { get }
	var subtitle: String { get }
	var systemName: String { get }
}
