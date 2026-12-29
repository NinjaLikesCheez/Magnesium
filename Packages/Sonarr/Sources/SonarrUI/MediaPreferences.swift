import SonarrAPI
import SwiftUI

extension ServerPreferences {
	var media: some View {
		Group {
			Section("Folders and scanning") {
				toggle("createEmptySeriesFolders", "Create empty series folders")
				toggle("deleteEmptyFolders", "Delete empty folders")
				toggle("autoUnmonitorPreviouslyDownloadedEpisodes", "Unmonitor deleted episodes")
				choose("rescanAfterRefresh", "Rescan after refresh", ["always", "afterManual", "never"])
				toggle("enableMediaInfo", "Analyze media files")
				choose("fileDate", "Set file dates", ["none", "localAirDate", "utcAirDate"])
				Text(
					"Unmonitoring deleted episodes prevents automatic replacement. Disabling rescans can leave stale file records."
				)
				.font(.footnote)
			}
			Section("Import policy") {
				choose("downloadPropersAndRepacks", "Propers and repacks", ["preferAndUpgrade", "doNotUpgrade", "doNotPrefer"])
				choose("episodeTitleRequired", "Require episode title", ["always", "bulkSeasonReleases", "never"])
				toggle("skipFreeSpaceCheckWhenImporting", "Skip free space checks")
				if value("skipFreeSpaceCheckWhenImporting") == "true" {
					Text("Imports may fill the disk.").foregroundStyle(.orange)
				} else {
					settingText("minimumFreeSpaceWhenImporting", "Minimum free space (MB, at least 100)")
				}
				toggle("copyUsingHardlinks", "Use hardlinks when possible")
				toggle("importExtraFiles", "Import extra files")
				if value("importExtraFiles") == "true" { settingText("extraFileExtensions", "File extensions") }
				toggle("useScriptImport", "Use import script")
				if value("useScriptImport") == "true" {
					Text("Use only a trusted script on the Sonarr host. It runs with the server’s permissions.")
					settingText("scriptImportPath", "Script path")
				}
			}
			if unixHost {
				Section("Linux and macOS permissions") {
					toggle("setPermissionsLinux", "Set permissions")
					if value("setPermissionsLinux") == "true" {
						settingText("chmodFolder", "Folder mode")
						settingText("chownGroup", "Group")
						Text("Incorrect permissions may prevent access to imported media.")
					}
				}
			}
			Section("Recycling") {
				settingText("recycleBin", "Recycle bin on server")
				if !value("recycleBin").isEmpty { settingText("recycleBinCleanupDays", "Days before permanent removal") }
				Text(
					"An empty path disables recycling. Cleanup permanently deletes expired files. Set days to 0 to disable cleanup."
				)
			}
		}
	}
	@ViewBuilder private func settingText(_ key: String, _ title: String) -> some View {
		if draft?.values[key] != nil {
			VStack(alignment: .leading) {
				Text(title).font(.caption); entry(key, title)
			}
		}
	}
}
