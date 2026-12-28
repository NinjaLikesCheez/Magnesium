//
//  DelugeSettings.swift
//  Magnesium
//
//  Created by ninji on 11/04/2025.
//
import Common
import Deluge
import Foundation
import Observation
import TorrentSession

struct DelugeSettings {
	var id = UUID().uuidString
	var name = ""
	var address = ""
	var password = ""
	var basicAuthentication = ServerBasicAuthentication()

	init() {}

	init(server: TorrentServer) {
		id = server.id
		name = server.name
		let decoder = JSONDecoder()
		if let settings = try? decoder.decode(DelugeServerSettings.self, from: server.data) {
			address = settings.url.absoluteString
		}
		if let data = server.keychainData, let secrets = try? decoder.decode(DelugeKeychainData.self, from: data) {
			password = secrets.password
			basicAuthentication = secrets.basicAuthentication?.toServerBasicAuthentication() ?? .init()
		}
	}

	private var url: URL? {
		guard let url = URL(string: address, encodingInvalidCharacters: false),
			let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
			let host = url.host, !host.isEmpty, url.user == nil, url.password == nil
		else { return nil }
		return url
	}

	var isValid: Bool {
		!name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && url != nil && !password.isEmpty
			&& (!basicAuthentication.enabled || basicAuthentication.toAPIClient() != nil)
	}

	@MainActor
	func makeServer() async throws(ServerSettingsError) -> TorrentServer {
		guard isValid, let url else {
			throw .invalidState(message: "Invalid URL, ensure you add http(s)://")
		}

		let client = Deluge(
			baseURL: url,
			password: password,
			basicAuthentication: basicAuthentication.toAPIClient()
		)

		let authenticated: Bool

		do throws(Deluge.Error) {
			authenticated = try await client.request(.authenticate(password))
			if !authenticated {
				throw Deluge.Error.response(.unauthenticated)
			}
		} catch {
			let settingsError = error.intoServerSettingsError()
			ErrorReporting.capture(settingsError, feature: .login, operation: .authenticate)
			throw settingsError
		}

		let serverSettings = DelugeServerSettings(url: url)
		let keychain = DelugeKeychainData(
			password: password,
			basicAuthentication: basicAuthentication.toAPIClient()
		)

		let encoder = JSONEncoder()
		let data: Data
		let keychainData: Data

		do {
			data = try encoder.encode(serverSettings)
			keychainData = try encoder.encode(keychain)
		} catch {
			ErrorReporting.capture(error, feature: .encoding, operation: .serverSettings)
			throw .invalidState(message: error.localizedDescription)
		}

		return .init(
			id: id,
			name: name.trimmingCharacters(in: .whitespacesAndNewlines),
			type: .deluge,
			data: data,
			keychainData: keychainData
		)
	}
}

fileprivate extension Deluge.Error {
	func intoServerSettingsError() -> ServerSettingsError {
		switch self {
		case let .encoding(error):
			.invalidState(message: error.localizedDescription)
		case let .decoding(error):
			.invalidState(message: error.localizedDescription)
		case let .request(error):
			error.intoServerSettingsError()
		case let .response(error):
			error.intoServerSettingsError()
		}
	}
}

fileprivate extension Deluge.ResponseError {
	func intoServerSettingsError() -> ServerSettingsError {
		switch self {
		case let .message(message: message):
			if let message {
				.invalidState(message: message)
			} else {
				.unknown(message: "Please try again later")
			}
		case .unauthenticated:
			.unableToAuthenticate
		default:
			.unknown(message: "Please try again later!")
		}
	}
}

fileprivate extension RequestError {
	func intoServerSettingsError() -> ServerSettingsError {
		switch self {
		case let .urlError(error):
			.request(message: error.localizedDescription)
		case let .invalidRequest(error):
			.request(message: error.localizedDescription)
		case let .unknown(error):
			.unknown(message: error.localizedDescription)
		}
	}
}
