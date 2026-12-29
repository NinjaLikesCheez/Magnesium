import SonarrAPI
import SwiftUI

struct ClientSummary: View {
	let item: Provider
	var body: some View {
		Text(item.resource["enable"].enabled ? "Enabled" : "Disabled")
		Text(item.resource["protocol"].string.capitalized + " · Priority " + item.resource["priority"].string)
		let categories = item.fields.filter { $0.fieldName.lowercased().contains("category") && !Provider.sensitive($0) }
		ForEach(categories, id: \.fieldName) { field in
			if !field["value"].string.isEmpty { Text(field.labelText + ": " + field["value"].string) }
		}
	}
}
