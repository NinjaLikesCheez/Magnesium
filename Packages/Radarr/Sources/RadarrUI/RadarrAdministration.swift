import SwiftUI

struct RadarrAdministration: View {
	let session: RadarrSession
	let name: String

	var body: some View {
		List {
			Section {
				NavigationLink { MediaPolicies(session: session, name: name) } label: {
					Label("Media & Quality", systemImage: "film")
				}
				NavigationLink { ReleasePolicies(session: session, name: name) } label: {
					Label("Release Policies", systemImage: "line.3.horizontal.decrease.circle")
				}
			} header: {
				Text(verbatim: name).textCase(nil)
			}
			Section("Connections & Imports") {
				NavigationLink { ProviderManagement(session: session, name: name) } label: {
					Label("Providers", systemImage: "network")
				}
				NavigationLink { RemoteMappings(session: session, name: name) } label: {
					Label("Remote Path Mappings", systemImage: "point.3.connected.trianglepath.dotted")
				}
				NavigationLink { ListAndMetadata(session: session, name: name) } label: {
					Label("Import Lists & Metadata", systemImage: "list.bullet.rectangle")
				}
			}
			Section("System") {
				NavigationLink { HostAdministration(session: session, name: name) } label: {
					Label("Host Settings", systemImage: "gearshape")
				}
				NavigationLink { BackupRecovery(session: session, name: name) } label: {
					Label("Backups & Restore", systemImage: "externaldrive")
				}
				NavigationLink { ServerOperations(session: session, name: name) } label: {
					Label("Server Operations", systemImage: "server.rack")
				}
			}
		}
		.navigationTitle("Administration")
	}
}
