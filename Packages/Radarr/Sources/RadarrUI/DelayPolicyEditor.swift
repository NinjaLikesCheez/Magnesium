import RadarrAPI
import SwiftUI

struct DelayPolicyEditor: View {
	let fields: ReleasePolicyFields

	var body: some View {
		Section(fields.draft.id == 1 ? "Fallback for Unmatched Movies" : "Protocol Priority") {
			Toggle("Enable Usenet", isOn: fields.flag("enableUsenet"))
			Toggle("Enable Torrents", isOn: fields.flag("enableTorrent"))
			Picker("Preferred Protocol", selection: fields.text("preferredProtocol")) {
				Text("Usenet").tag("usenet")
				Text("Torrent").tag("torrent")
			}
			Text("Radarr favors the preferred protocol when comparing otherwise equal releases.")
		}
		Section("Delays in Minutes") {
			ReleasePolicyNumber("Usenet", value: fields.integer("usenetDelay"))
			ReleasePolicyNumber("Torrent", value: fields.integer("torrentDelay"))
			Text("Zero means no wait. Longer delays give better releases time to appear.")
		}
		Section("Bypass Delay") {
			Toggle("Highest Quality on Preferred Protocol", isOn: fields.flag("bypassIfHighestQuality"))
			Toggle("Minimum Custom Format Score Met", isOn: fields.flag("bypassIfAboveCustomFormatScore"))
			ReleasePolicyNumber("Minimum Score", value: fields.integer("minimumCustomFormatScore"))
		}
	}
}
