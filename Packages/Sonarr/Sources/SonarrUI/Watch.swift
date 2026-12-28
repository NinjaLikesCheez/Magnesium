import Foundation
import SonarrAPI

extension Library {
	func watchLive() async {
		let ticket = UUID()
		streamID = ticket
		var delay = 15
		while !Task.isCancelled && streamID == ticket {
			do {
				try await client.subscribe { [weak self] hints in
					guard let self, !Task.isCancelled, self.streamID == ticket else { return }
					await self.applyLive(hints)
				}
			} catch {
				guard !Task.isCancelled, streamID == ticket else { return }
				await applyLive(.all)
			}
			do { try await Task.sleep(for: .seconds(delay)) } catch { return }
			delay = min(120, delay * 2)
		}
	}
	private func applyLive(_ hints: LiveHints) async {
		if hints.contains(.health) { jobs.healthRevision = UUID() }
		if hints.contains(.activity) { activityRevision = UUID() }
		if hints.contains(.commands) { await jobs.refresh() }
		if hints.contains(.library), !Task.isCancelled {
			monitoringRevision = UUID()
			await refresh()
		}
	}
}
