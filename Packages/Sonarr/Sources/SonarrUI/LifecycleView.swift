import SonarrAPI
import SwiftUI

struct LifecycleView: View {
	let client: Client
	let jobs: Jobs
	let server: String
	@State private var host: HostStatus?
	@State private var releases: [Wire] = []
	@State private var mechanism = ""
	@State private var review: PowerAction?
	@State private var busy = false
	@State private var message = ""
	@State private var locked = false
	private var target: String {
		releases.first { $0["latest"].enabled && $0["installable"].enabled }?["version"].string ?? ""
	}
	var body: some View {
		List {
			if busy { ProgressView() }
			if !message.isEmpty { Text(message) }
			if let host {
				Section(server) {
					Text("Installed: " + host.version)
					Text(host.branch ?? "")
					Button("Check for Updates") { Task { await load(check: true) } }
					if host.supportsUpdates(mechanism) {
						NavigationLink("Update Settings") {
							ServerPreferences(client: client, server: server, section: .host, updatesOnly: true)
						}
						if !target.isEmpty {
							Text("Make a backup first. Installing stops the service and may require a restart.")
							Button("Install " + target) { review = .update }
						}
					} else {
						Text(host.packageUpdateMechanismMessage ?? "Update using the package manager or container host.")
					}
				}
				Section("Version history") {
					ForEach(releases.indices, id: \.self) { index in
						let row = releases[index]
						SonarrDisclosure(LocalizedStringKey(row["version"].string + " · " + row["releaseDate"].string)) {
							if row["installedOn"] != .null { Text("Installed " + row["installedOn"].string) }
							ForEach(["new", "fixed"], id: \.self) { key in
								let notes = row["changes"][key].items
								ForEach(notes.indices, id: \.self) { offset in Text(notes[offset].string) }
							}
						}
					}
				}
				Section("Service") {
					Button("Restart", role: .destructive) { review = .restart }
					Button("Shut Down", role: .destructive) { review = .shutdown }
					Text("Shutdown may require starting Sonarr from the host.")
				}
			} else {
				Button("Retry") { Task { await load() } }
			}
		}.navigationTitle("Updates and Power").disabled(busy || locked)
			.task { await load() }
			.confirmationDialog(
				"Confirm on " + server + "?", isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } }),
				titleVisibility: .visible, presenting: review
			) { action in
				Button(action == .update ? "Install " + target : action.rawValue.capitalized, role: .destructive) {
					Task { await perform(action) }
				}
			}
	}
	private func load(check: Bool = false) async {
		guard !busy else { return }
		busy = true; defer { busy = false }
		do {
			host = try await client.hostStatus()
			if check {
				await jobs.submit(.checkVersion)
				for _ in 0..<30 {
					guard jobs.busy(.checkVersion), !Task.isCancelled else { break }
					try await Task.sleep(for: .seconds(2)); await jobs.refresh()
				}
			}
			guard !jobs.busy(.checkVersion) else { message = "Still checking. Refresh later."; return }
			mechanism = try await client.settings(.host).values["updateMechanism"] ?? ""
			releases = try await client.get("update")
			message = ""
		} catch { message = "Unable to verify update status." }
	}
	private func perform(_ action: PowerAction) async {
		guard let before = host, !busy, !locked else { return }
		busy = true; defer { busy = false }
		do {
			if action == .update {
				let job = try await client.applyUpdate(target)
				jobs.trackImport(job)
				if !job.pending && job.status != "completed" { message = "Update failed."; return }
			} else {
				try await client.power(action)
			}
			message = "Request accepted. Waiting for the service."
		} catch ConfigError.outdated { message = "Target changed. Check for updates again."; return } catch Failure
			.unsupported { message = "Update using the package manager or container host."; return } catch {
			message = "Request not verified. Check Sonarr before retrying."
		}

		if action == .shutdown { locked = true; message = "Shutdown not verified. Check the host."; return }
		for _ in 0..<18 {
			do { try await Task.sleep(for: .seconds(5)) } catch { return }
			if let after = try? await client.hostStatus(), after.instanceName == before.instanceName,
				after.started != nil, after.started != before.started {
				host = after
				message =
					action == .update && after.version != target
					? "Restarted but target version not verified." : "Verified " + after.version
				return
			}
		}
		message = "Could not verify restart. Check server status before retrying."
	}
}
