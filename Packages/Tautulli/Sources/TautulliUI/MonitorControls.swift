import SwiftUI
import TautulliAPI

struct MonitorControls: View {
	@Bindable var monitor: ForegroundMonitor
	let select: (LiveStream) -> Void
	@State private var expanded = false

	var body: some View {
		DisclosureGroup("Foreground Alerts and Shortcuts", isExpanded: $expanded) {
			Toggle("Collect alerts while viewing activity", isOn: $monitor.enabled)
			if monitor.enabled {
				Toggle("Quiet from 10 PM to 7 AM local time", isOn: $monitor.quiet)
				ForEach(monitor.events) { event in
					LabeledContent(event.kind.rawValue) { Text(event.date, style: .time) }
				}
				Button("Clear and Disable Alerts") { monitor.enabled = false }
			}
			Toggle(
				"Use this server for the stream count Shortcut",
				isOn: Binding(
					get: { ShortcutSelection.shared.monitor === monitor },
					set: { ShortcutSelection.shared.monitor = $0 ? monitor : nil }))
			Text("Counts only. No background polling or push. Leaving activity clears the snapshot.")
				.font(.footnote).foregroundStyle(.secondary)
		}
		TimelineView(.periodic(from: .now, by: 10)) { context in
			if let updated = monitor.updated, monitor.count(at: context.date) != nil {
				LabeledContent("Last refresh") { Text(updated, style: .time) }
				if let pinned = monitor.pinned {
					Button("Pinned stream · \(pinned.state)") { select(pinned) }
					Button("Unpin Stream") { monitor.pin(nil) }
				}
			} else if monitor.updated != nil {
				Text("Activity expired")
			}
		}
	}
}
