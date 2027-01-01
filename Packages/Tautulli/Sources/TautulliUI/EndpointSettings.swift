import Common
import Foundation
import SwiftUI
import TautulliAPI

extension Connection {
	var isHTTPS: Bool { URLComponents(string: address)?.scheme?.lowercased() == "https" }
}

struct EndpointSettings: View {
	let model: ConnectionForm.Model
	let changed: () -> Void

	var body: some View {
		Section {
			Picker("Edit", selection: Binding(get: { model.editingAlternate }, set: { model.selectAlternate($0) })) {
				Text("Active").tag(false)
				Text("Alternate").tag(true)
			}
			.pickerStyle(.segmented)
			if model.editingAlternate, let active = model.session.connection {
				Text("Active: \(active.address)").privacySensitive()
				if model.session.alternate != nil {
					Button("Forget Alternate", role: .destructive) {
						if model.forgetAlternate() { changed() }
					}
				}
			}
		} header: {
			Text("Server Addresses")
		} footer: {
			Text("Use HTTPS and separate credentials for LAN and remote access. Switch manually after testing.")
			if model.editingAlternate && model.session.alternate == nil {
				Text("The first test contacts both addresses to verify they use the same Plex server.")
			}
		}
	}
}

struct EndpointMismatch: VisualError, Identifiable {
	let id = UUID()
	let title = "Different Plex Server"
	let systemName = "exclamationmark.triangle"
	let subtitle = "This address does not match the verified Plex server. Check the URL or add a separate installation."
}
