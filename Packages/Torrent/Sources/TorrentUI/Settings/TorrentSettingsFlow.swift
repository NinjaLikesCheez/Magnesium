import SwiftUI

public struct TorrentSettingsFlow: View {
	let preferences: TorrentPreferences
	let session: TorrentSession

	public init(preferences: TorrentPreferences, session: TorrentSession) {
		self.preferences = preferences
		self.session = session
	}

	public var body: some View {
		TorrentSettingsListView()
			.environment(preferences)
			.environment(session)
	}
}
