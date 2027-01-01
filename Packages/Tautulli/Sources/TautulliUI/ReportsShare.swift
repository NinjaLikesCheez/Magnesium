import SwiftUI
import UIKit

final class ReportFile: Identifiable, Sendable {
	let id = UUID()
	let url: URL

	init(data: Data, metadata: Bool) throws {
		let name = metadata ? "Metadata.json" : "Usage.csv"
		let directory = FileManager.default.temporaryDirectory.appending(path: id.uuidString, directoryHint: .isDirectory)
		url = directory.appending(path: name)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
		do {
			try data.write(to: url, options: [.atomic, .completeFileProtection])
		} catch {
			try? FileManager.default.removeItem(at: directory)
			throw error
		}
	}

	func remove() {
		try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
	}

	func finish(completed: Bool) {
		// Cancellation and successful handoff have the same retention policy.
		remove()
	}

	deinit { remove() }
}

struct ReportsShare: UIViewControllerRepresentable {
	let file: ReportFile
	let done: @MainActor () -> Void

	func makeUIViewController(context: Context) -> UIActivityViewController {
		let controller = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
		controller.completionWithItemsHandler = { [file, done] _, completed, _, _ in
			file.finish(completed: completed)
			Task { @MainActor in done() }
		}
		return controller
	}

	func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
