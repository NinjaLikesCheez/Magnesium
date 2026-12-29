import SonarrAPI
import SwiftUI

extension ProviderEditor {
	var indexerOptions: some View {
		Section("Indexer") {
			Text(draft.resource["protocol"].string.capitalized)
			ForEach(type.switches, id: \.self) { key in
				flag(key, type.label(key)).disabled(!type.supports(key, resource: draft.resource))
			}
			numeric("priority", "Priority", 1...50)
			numeric("seasonSearchMaximumSingleEpisodeAge", "Single episode age (days)", 0...36500)
			ClientChoice(client: client, draft: $draft)
		}
	}
	func numeric(_ key: String, _ title: String, _ range: ClosedRange<Int>) -> some View {
		let number = Binding(
			get: { draft.resource[key].integer ?? range.lowerBound }, set: { draft.resource[key] = .int($0) })
		return HStack {
			Text(title)
			TextField(title, value: number, format: .number).multilineTextAlignment(.trailing)
			if !range.contains(number.wrappedValue) { Text("Out of range").foregroundStyle(.red) }
		}
	}
}

private struct ClientChoice: View {
	let client: Client
	@Binding var draft: Provider
	@State private var choices: [DestinationClient] = []
	var body: some View {
		let key = "downloadClientId"
		let selected = draft.resource[key].integer ?? 0
		Picker("Download client", selection: Binding(get: { selected }, set: { draft.resource[key] = .int($0) })) {
			Text("Any compatible client").tag(0)
			if selected != 0 && !choices.contains(where: { $0.id == selected }) { Text("Current #\(selected)").tag(selected) }
			ForEach(choices) { item in Text(item.name).tag(item.id) }
		}.task {
			let all: [DestinationClient] = (try? await client.get("downloadclient")) ?? []
			choices = all.filter { $0.protocol == draft.resource["protocol"].string }
		}
	}
}
