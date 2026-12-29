import SonarrAPI
import SwiftUI

extension ServerPreferences {
	var naming: some View {
		Group {
			Section("Episode names") {
				toggle("renameEpisodes", "Rename episodes")
				Text("Changing a pattern does not rename existing files. Review a separate rename operation first.")
				pattern("standardEpisodeFormat", "Standard", ["singleEpisodeExample", "multiEpisodeExample"])
				pattern("dailyEpisodeFormat", "Daily", ["dailyEpisodeExample"])
				pattern("animeEpisodeFormat", "Anime", ["animeEpisodeExample", "animeMultiEpisodeExample"])
				choose(
					"multiEpisodeStyle", "Multi-episode style", ["0", "1", "2", "3", "4", "5"],
					labels: ["0": "Extend", "1": "Duplicate", "2": "Repeat", "3": "Scene", "4": "Range", "5": "Prefixed range"])
				toggle("replaceIllegalCharacters", "Replace illegal characters")
				choose(
					"colonReplacementFormat", "Replace colons", ["0", "1", "2", "3", "4", "5"],
					labels: ["0": "Delete", "1": "Dash", "2": "Space dash", "3": "Space dash space", "4": "Smart", "5": "Custom"])
				if value("colonReplacementFormat") == "5" { entry("customColonReplacementFormat", "Custom replacement") }
			}
			Section("Folders") {
				pattern("seriesFolderFormat", "Series", ["seriesFolderExample"])
				pattern("seasonFolderFormat", "Season", ["seasonFolderExample"])
				pattern("specialsFolderFormat", "Specials", ["specialsFolderExample"])
			}
			if previewing { ProgressView("Checking names") }
			if let previewFailure { Text(previewFailure) }
		}
	}
	@ViewBuilder func entry(_ key: String, _ title: String) -> some View {
		if draft?.values[key] != nil {
			Text(title).font(.caption)
			TextField(title, text: binding(key)).autocorrectionDisabled().accessibilityLabel(title)
			error(key)
		}
	}
	@ViewBuilder private func pattern(_ key: String, _ title: String, _ keys: [String]) -> some View {
		let tokens = [
			"{Series Title}", "{Series Year}", "{season:00}", "{episode:00}", "{Episode Title}", "{Quality Full}",
			"{Air-Date}", "{absolute:000}",
		]
		VStack(alignment: .leading, spacing: 8) {
			HStack {
				Text(title).font(.headline)
				Spacer()
				Menu("Insert Token") {
					ForEach(tokens, id: \.self) { token in Button(token) { binding(key).wrappedValue += token } }
				}
			}
			entry(key, title)
			if let examples {
				ForEach(keys, id: \.self) { sample in
					if let text = examples[sample], !text.isEmpty {
						Text(text).font(.footnote).foregroundStyle(.secondary)
					} else {
						Text("Invalid \(title.lowercased()) pattern").foregroundStyle(.red)
					}
				}
			}
		}
	}
	func preview() async {
		guard let draft, section == .naming else { return }
		examples = nil
		previewing = true
		previewFailure = nil
		do {
			try await Task.sleep(for: .milliseconds(350))
			let result = try await client.namingExamples(draft)
			try Task.checkCancellation()
			examples = result
		} catch {
			guard !Task.isCancelled else { return }
			previewFailure = "Could not verify these patterns. Edit or reload to retry."
		}
		previewing = false
	}
}
