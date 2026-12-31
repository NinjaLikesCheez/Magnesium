import CommonUI
import RadarrAPI
import SwiftUI

#if os(iOS)
	import UIKit
#endif

struct Diagnostics: View {
	@State private var model: Model
	@State private var copied: String?
	let name: String

	init(session: RadarrSession, name: String) {
		_model = State(initialValue: Model(session: session))
		self.name = name
	}

	var body: some View {
		List {
			if model.generation == model.session.generation {
				Text(verbatim: name).font(.headline).privacySensitive()
				section("Health", model.health) { checks in
					if checks.isEmpty { Text("No issues reported") }
					ForEach(Array(checks.enumerated()), id: \.offset) { _, check in
						healthRow(check)
					}
					if checks.contains(where: \.linksToFolders) {
						NavigationLink("Review Root Folders") { folders }
					}
				}
				section("Storage", model.storage) { disks in
					if disks.isEmpty { Text("No volumes reported") }
					let titles = Self.volumeTitles(disks)
					ForEach(Array(disks.enumerated()), id: \.offset) { index, disk in
						volume(disk, title: titles[index])
					}
					Text("Radarr may omit inaccessible volumes.").font(.footnote).foregroundStyle(.secondary)
					NavigationLink("Check Root Folder Access") { folders }
				}
				section("Server", model.status) { status in
					LabeledContent("Radarr", value: status.version)
					LabeledContent("Environment", value: status.environment)
				}
				if let summary = model.summary { sharing(summary) }
			}
		}
		.navigationTitle("Diagnostics")
		.task(id: model.health.request) { await model.health.refresh() }
		.task(id: model.storage.request) { await model.storage.refresh() }
		.task(id: model.status.request) { await model.status.refresh() }
		.refreshable { await model.refresh() }
	}

	private var folders: some View {
		RootFolders(model: model.session.rootFolders, name: name)
	}

	private func section<Value: Sendable>(
		_ title: String, _ reading: Reading<Value>, @ViewBuilder content: (Value) -> some View
	) -> some View {
		Section {
			if reading.problem != nil, reading.value != nil {
				Label("Showing previous results", systemImage: "clock")
			}
			if let value = reading.value { content(value) }
			if reading.loading {
				ProgressView("Refreshing \(title)")
			} else if let problem = reading.problem {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Retry \(title)") { reading.request = UUID() }
			} else {
				Button("Refresh \(title)", systemImage: "arrow.clockwise") { reading.request = UUID() }
			}
		} header: {
			Text(title)
		}
	}

	private func healthRow(_ check: HealthCheck) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			let icon = check.severity == .ok ? "checkmark.circle" : "exclamationmark.triangle"
			Label(check.severity.rawValue.capitalized, systemImage: icon)
				.font(.headline)
			if let message = check.message, !message.isEmpty {
				Text(verbatim: message).privacySensitive()
			} else {
				Text("Review this check in Radarr under System → Status.")
			}
		}.accessibilityElement(children: .combine)
	}

	static func volumeTitles(_ disks: [DiskSpace]) -> [String] {
		let groups = Dictionary(grouping: disks, by: \.label)
		return disks.enumerated().map { index, disk in
			let path = disk.path.flatMap { $0.isEmpty ? nil : $0 }
			guard let label = disk.label, !label.isEmpty else { return path ?? "Volume \(index + 1)" }
			guard let path, path != label, groups[label, default: []].count > 1 else { return label }
			return "\(label)\n\(path)"
		}
	}

	private func volume(_ disk: DiskSpace, title: String) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			Text(verbatim: title)
				.font(.headline).privacySensitive()
			if disk.hasCapacity, let free = disk.freeSpace, let total = disk.totalSpace {
				Text("\(free, format: .byteCount(style: .file)) free of \(total, format: .byteCount(style: .file))")
			} else {
				Text("Capacity unknown").foregroundStyle(.secondary)
			}
		}.accessibilityElement(children: .combine)
	}

	private func sharing(_ summary: String) -> some View {
		Section("Redacted Summary") {
			Text(verbatim: summary).font(.callout)
			#if os(iOS)
				Button(copied == summary ? "Summary Copied" : "Copy Summary", systemImage: "doc.on.doc") {
					guard model.summary == summary else { return }
					UIPasteboard.general.string = summary
					copied = summary
				}
			#elseif !os(tvOS)
				ShareLink(item: summary)
			#endif
		}
	}
}
