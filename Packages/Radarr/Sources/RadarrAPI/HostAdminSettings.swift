import Foundation

/// Only these settings leave the wire layer. Passwords and masks travel from a fresh
/// read to the same installation's PUT, never through an editable draft.
package struct HostAdminSettings: Sendable, Equatable, CustomStringConvertible {
	package enum Field: String, CaseIterable, Sendable {
		case instanceName, launchBrowser, analyticsEnabled
		case bindAddress, port, urlBase, allowedHosts, enableSsl, sslPort, sslCertPath, sslKeyPath
		case authenticationMethod, authenticationRequired, trustedNetworks
		case proxyEnabled, proxyType, proxyHostname, proxyPort, proxyBypassFilter, proxyBypassLocalAddresses

		package var toggle: Bool {
			switch self {
			case .launchBrowser, .analyticsEnabled, .enableSsl, .proxyEnabled, .proxyBypassLocalAddresses: true
			default: false
			}
		}

		fileprivate func encoded(_ text: String) throws -> FilterValue {
			if toggle {
				guard let value = Bool(text) else { throw RadarrError.validation }
				return .flag(value)
			}
			if self == .port || self == .sslPort || self == .proxyPort {
				guard let port = UInt16(text), port > 0 else { throw RadarrError.validation }
				return .integer(Int(port))
			}
			return .text(text)
		}
	}

	package var description: String { "Host settings (redacted)" }
	private var values: [Field: String] = [:]
	private let proxyCredentials: Bool
	private let hasLogin: Bool
	private let hasCertificatePassword: Bool

	fileprivate init(_ resource: [String: FilterValue]) throws {
		func present(_ key: String) -> Bool {
			guard let value = resource[key] else { return false }
			return value != .null && value != .text("")
		}
		proxyCredentials = present("proxyPassword") || present("proxyUsername")
		hasLogin = present("username") && present("password")
		hasCertificatePassword = present("sslCertPassword")
		// A partial replacement would reset omitted non-nullable settings to server defaults.
		guard resource["id"] == .integer(1), case .integer = resource["backupInterval"],
			case .integer = resource["backupRetention"], case .integer = resource["logSizeLimit"],
			case .flag = resource["updateAutomatically"], case .flag = resource["trustCgnatIpAddresses"],
			case .text = resource["certificateValidation"], case .text = resource["updateMechanism"]
		else { throw RadarrError.invalidResponse }
		for field in Field.allCases {
			switch resource[field.rawValue] {
			case .flag(let flag) where field.toggle: values[field] = String(flag)
			case .integer(let port) where [.port, .sslPort, .proxyPort].contains(field): values[field] = String(port)
			case .text(let text) where !field.toggle && ![Field.port, .sslPort, .proxyPort].contains(field):
				values[field] = text
			case .none, .null: continue
			default: throw RadarrError.invalidResponse
			}
		}
		let required: [Field] = [.port, .bindAddress, .enableSsl, .sslPort, .authenticationMethod,
			.authenticationRequired, .proxyEnabled, .proxyType, .proxyPort, .launchBrowser, .analyticsEnabled,
			.proxyBypassLocalAddresses]
		guard required.allSatisfy({ values[$0] != nil }) else { throw RadarrError.invalidResponse }
	}

	package subscript(_ field: Field) -> String? { values[field] }

	package func options(_ field: Field) -> [String] {
		switch field {
		case .authenticationMethod: hasLogin ? ["forms"] : []
		case .authenticationRequired:
			values[.allowedHosts] == nil
				? ["enabled", "disabledForLocalAddresses"]
				: ["enabled", "disabledForLocalAddresses", "disabledForLocalhost"]
		case .proxyType: ["http", "socks4", "socks5"]
		default: []
		}
	}

	package func allows(_ edits: [Field: String]) -> Bool {
		for (field, text) in edits {
			guard values[field] != nil, (try? field.encoded(text)) != nil,
				text.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
			if [.proxyHostname, .proxyPort, .proxyType].contains(field), proxyCredentials { return false }
			if [.sslCertPath, .sslKeyPath].contains(field), hasCertificatePassword { return false }
			if [.authenticationMethod, .authenticationRequired, .proxyType].contains(field),
				!options(field).contains(text) { return false }
			if field == .bindAddress && text.isEmpty { return false }
			if field == .urlBase && !text.isEmpty && (!text.hasPrefix("/") || text.contains("//")) { return false }
			if field == .proxyHostname && text.contains(where: { "@/?#".contains($0) }) { return false }
		}
		return !edits.isEmpty
	}

	fileprivate func matches(_ other: Self) -> Bool {
		self == other && Field.allCases.allSatisfy { field in
			(self[field] ?? "").utf8.elementsEqual((other[field] ?? "").utf8)
		}
	}
}

extension RadarrClient {
	package func hostSettings() async throws -> HostAdminSettings {
		try HostAdminSettings(await get("config/host"))
	}

	package func updateHost(_ reviewed: HostAdminSettings, edits: [HostAdminSettings.Field: String]) async throws {
		guard reviewed.allows(edits) else { throw RadarrError.validation }
		var resource: [String: FilterValue] = try await get("config/host")
		guard try reviewed.matches(HostAdminSettings(resource)) else { throw RadarrError.validation }
		// ConfigFileProvider ignores ApiKey; never echo it in a request body.
		resource.removeValue(forKey: "apiKey")
		for (field, text) in edits { resource[field.rawValue] = try field.encoded(text) }
		let expected = try HostAdminSettings(resource)
		let reply: [String: FilterValue] = try await put("config/host/1", body: resource, expectedStatus: 202)
		guard let saved = try? HostAdminSettings(reply), expected.matches(saved) else {
			throw RadarrWriteError.uncertain
		}
	}
}
