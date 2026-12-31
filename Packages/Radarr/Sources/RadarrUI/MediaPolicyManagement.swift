import RadarrAPI
import SwiftUI

extension MediaPolicyEditor {
	@ViewBuilder var management: some View {
		Section {
			toggle("Create empty movie folders", .createEmptyMovieFolders)
			toggle("Delete empty folders", .deleteEmptyFolders)
			toggle("Automatically rename folders", .autoRenameFolders)
			toggle("Unmonitor deleted movies", .autoUnmonitorPreviouslyDownloadedMovies)
		} header: { Text("Folders and files") } footer: {
			Text("These settings can change folders and monitoring when Radarr processes files.")
		}
		Section {
			toggle("Use hardlinks instead of copying", .copyUsingHardlinks)
			toggle("Import extra files", .importExtraFiles)
			if model.value(.importExtraFiles) == "true" { input("Extensions, separated by commas", .extraFileExtensions) }
			toggle("Use an import script", .useScriptImport)
			if model.value(.useScriptImport) == "true" { input("Server script path", .scriptImportPath) }
		} header: { Text("Importing") } footer: {
			Text("Hardlinks require the same filesystem and share file content. Only use a trusted script: "
				+ "Radarr can run it on the server during imports.")
		}
		Section {
			toggle("Skip free space check", .skipFreeSpaceCheckWhenImporting)
			input("Minimum free space (MB)", .minimumFreeSpaceWhenImporting)
		} header: { Text("Disk space") } footer: {
			Text("Radarr reserves this much space beyond the imported file size. Skipping the check can fill the disk.")
		}
		Section("Scanning and file handling") {
			toggle("Analyze video files", .enableMediaInfo)
			choice("Rescan after refresh", .rescanAfterRefresh,
				labels: ["always": "Always", "afterManual": "Manual refresh only", "never": "Never"])
			choice("File date", .fileDate,
				labels: ["none": "Keep original", "cinemas": "In cinemas", "release": "Release"])
			choice("Propers and repacks", .downloadPropersAndRepacks,
				labels: ["preferAndUpgrade": "Prefer and upgrade", "doNotUpgrade": "Don’t upgrade", "doNotPrefer": "Don’t prefer"])
		}
		Section {
			if model.snapshot?.windows == true {
				Text("Unix permissions aren’t available on Windows servers.")
			} else {
				toggle("Set permissions", .setPermissionsLinux)
				if model.value(.setPermissionsLinux) == "true" {
					input("Folder mode (octal)", .chmodFolder)
					input("Group (optional)", .chownGroup)
				}
			}
		} header: { Text("Permissions") } footer: {
			Text("Linux and macOS only. Check group membership on the server. Mode 777 allows everyone to write.")
		}
		Section {
			input("Recycle folder on server", .recycleBin)
			input("Cleanup after (days)", .recycleBinCleanupDays)
		} header: { Text("Recycling") } footer: {
			Text("Use an existing, writable folder dedicated to recycling, outside the library. "
				+ "A blank path disables recycling. Zero days disables automatic cleanup.")
		}
	}
}
