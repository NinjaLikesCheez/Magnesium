import SonarrAPI
import SwiftUI

extension ServerPreferences {
	@ViewBuilder var hostSettings: some View {
		Section("Server") {
			entry("instanceName", "Instance name")
			entry("applicationUrl", "Application URL")
			if !unixHost { toggle("launchBrowser", "Launch browser") }
			Text(
				"Verify the new endpoint in Connection settings. If locked out, repair routing or login on Sonarr."
			)
		}
		Section("Network") {
			entry("bindAddress", "Bind address")
			entry("port", "Port")
			entry("urlBase", "URL base")
			entry("allowedHosts", "Allowed hosts")
			entry("trustedNetworks", "Trusted networks")
			toggle("enableSsl", "HTTPS")
			entry("sslPort", "HTTPS port")
			entry("sslCertPath", "Certificate path")
			secret("sslCertPassword", "New certificate password")
		}
		Section("Sign in") {
			choose("authenticationMethod", "Method", ["basic", "forms"])
			choose("authenticationRequired", "Require authentication", ["enabled", "disabledForLocalAddresses"])
			entry("username", "Username")
			secret("password", "New password")
			secret("passwordConfirmation", "Confirm new password")
			Text(
				"Verify new credentials on Sonarr before retrying an unconfirmed save."
			)
		}
		Section("Proxy") {
			toggle("proxyEnabled", "Use proxy")
			choose("proxyType", "Type", ["http", "socks4", "socks5"])
			entry("proxyHostname", "Address")
			entry("proxyPort", "Port")
			entry("proxyUsername", "Username")
			secret("proxyPassword", "New proxy password")
			entry("proxyBypassFilter", "Bypass filter")
			toggle("proxyBypassLocalAddresses", "Bypass local addresses")
			choose("certificateValidation", "Certificate validation", ["enabled", "disabledForLocalAddresses", "disabled"])
			Text("Disabling validation allows untrusted certificates. Keep validation enabled.")
		}
		Section("Diagnostics") {
			toggle("analyticsEnabled", "Analytics")
			choose("logLevel", "Detail", ["info", "debug", "trace"])
			entry("logSizeLimit", "Log size limit")
		}
	}
	@ViewBuilder func secret(_ key: String, _ title: String) -> some View {
		if let draft, draft.values[key] != nil {
			SecureField(
				title,
				text: Binding(get: { draft.changed.contains(key) ? value(key) : "" }, set: { binding(key).wrappedValue = $0 }))
		}
	}
}
