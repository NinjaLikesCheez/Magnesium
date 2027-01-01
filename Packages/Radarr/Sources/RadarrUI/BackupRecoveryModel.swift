import Common
import Foundation
import Observation
import RadarrAPI

extension BackupRecovery {
	enum Action {
		case download(ServerBackup), remove(ServerBackup), restore(ServerBackup)
		case upload(String, BackupArchive), schedule(ServerBackup.Schedule)
	}

	struct Review: Identifiable {
		let id = UUID()
		let action: Action
	}

	enum Problem: VisualError, Identifiable {
		case inventory, schedule, archive, transfer, changed, uncertain, connection, busy
		var id: Self { self }
		var title: String { "Radarr Backups" }
		var systemName: String { "exclamationmark.triangle" }
		var subtitle: String {
			switch self {
			case .inventory: "Could not refresh backups. Check server support and try again."
			case .schedule: "The backup schedule is unavailable. Refresh to try again."
			case .archive: "Choose a trusted Radarr backup ZIP up to 128 MiB. This archive could not be read."
			case .transfer: "The backup could not be downloaded or saved. Check the archive and destination."
			case .changed: "Radarr rejected this request or the selection changed. Refresh and review it again."
			case .uncertain: "Could not verify the outcome. Check Radarr before submitting another request."
			case .connection: "Check that Radarr restarted. Repair the saved server address and API key if they changed."
			case .busy: "Another administration change is in progress. Review again when it finishes."
			}
		}
	}

	@Observable @MainActor final class Model {
		@ObservationIgnored private weak var session: RadarrSession?
		let generation: UUID
		private(set) var rows: [ServerBackup] = []
		private(set) var stale = true
		private(set) var busy = false
		private(set) var job: ServerBackup.Job?
		private(set) var schedule: ServerBackup.Schedule?
		var draft = ServerBackup.Schedule(interval: 1, retention: 1)
		var review: Review?
		var problem: Problem?
		private(set) var export: BackupArchive?
		private(set) var recovering = false
		private(set) var message: String?
		private var transfer = UUID()
		private var reservation: UUID?
		private var progressUnavailable = false
		var acknowledgementID: UUID? { recovering || progressUnavailable ? reservation : nil }
		var current: Bool { generation == session?.generation && session?.isConfigured == true }
		var available: Bool { current && !busy && reservation == nil && session?.adminWrite == nil }

		private func release(_ id: UUID) {
			guard current, session?.adminWrite == id else { return }
			reservation = nil
			session?.finishRestore(id)
			session?.adminWrite = nil
		}

		init(session: RadarrSession) {
			self.session = session
			generation = session.generation
			if let id = session.restoreID {
				reservation = id
				recovering = true
				message = "Verify the restore and restart in Radarr before acknowledging recovery."
			}
		}

		func refresh() async {
			guard current, !busy, review == nil, !recovering else { return }
			busy = true
			defer { busy = false }
			problem = nil
			await loadRows()
			guard current, !Task.isCancelled else { return }
			await loadSchedule()
		}

		private func loadRows() async {
			guard let session else { return }
			do {
				let result = try await session.withClient { try await $0.serverBackups() }
				guard current else { return }
				rows = result
				stale = false
			} catch {
				stale = true
				if current && !Task.isCancelled { problem = .inventory }
			}
		}

		private func loadSchedule() async {
			guard let session else { return }
			do {
				let result = try await session.withClient { try await $0.backupSchedule() }
				guard current else { return }
				schedule = result
				draft = result
			} catch {
				schedule = nil
				if current && problem == nil && !Task.isCancelled { problem = .schedule }
			}
		}

		func prepare(_ action: Action) {
			guard available, review == nil, export == nil else { return }
			switch action {
			case .download(let row), .remove(let row), .restore(let row):
				guard !stale, row.actionable, rows.contains(row) else { return }
			case .schedule(let value):
				guard schedule != nil, schedule != value, draft == value, value.valid else { return }
			case .upload: break
			}
			review = Review(action: action)
		}

		func select(_ data: Data, named name: String) {
			guard let archive = try? BackupArchive(data) else { problem = .archive; return }
			prepare(.upload(name, archive))
		}

		func select(_ url: URL) async {
			guard available else { return }
			busy = true
			let token = transfer
			let data = try? await Self.read(url)
			busy = false
			guard token == transfer, current, !Task.isCancelled else { return }
			guard let data else { problem = .archive; return }
			select(data, named: url.lastPathComponent)
		}

		@concurrent private static func read(_ url: URL) async throws -> Data {
			guard url.isFileURL, url.pathExtension.lowercased() == "zip" else { throw RadarrError.validation }
			let scoped = url.startAccessingSecurityScopedResource()
			defer { if scoped { url.stopAccessingSecurityScopedResource() } }
			let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
			guard values.isRegularFile == true, let size = values.fileSize, (1...BackupArchive.limit).contains(size)
			else { throw RadarrError.validation }
			let file = try FileHandle(forReadingFrom: url)
			defer { try? file.close() }
			var data = Data()
			while let chunk = try file.read(upToCount: min(1024 * 1024, size - data.count + 1)), !chunk.isEmpty {
				try Task.checkCancellation()
				guard data.count + chunk.count <= size else { throw RadarrError.validation }
				data.append(chunk)
			}
			guard data.count == size else { throw RadarrError.validation }
			return data
		}

		func clearFiles() {
			transfer = UUID()
			review = nil
			export = nil
		}

		func confirm(_ id: UUID) async {
			guard let review, review.id == id else { return }
			self.review = nil
			guard let session, available, !Task.isCancelled else { problem = .busy; return }
			busy = true
			defer { busy = false }
			problem = nil
			message = nil
			if case .download(let row) = review.action {
				let token = transfer
				do {
					let archive = try await session.withClient { try await $0.backupContents(row) }
					if current && token == transfer { export = archive }
				} catch {
					if current && token == transfer && !Task.isCancelled { problem = .transfer }
				}
				return
			}
			session.adminWrite = id
			defer { if reservation != id { release(id) } }
			switch review.action {
			case .download: break
			case .schedule(let value): await save(value, id: id)
			case .remove(let row): await remove(row, id: id)
			case .restore(let row): await restore(id) { try await $0.restoreBackup(row) }
			case .upload(_, let archive): await restore(id) { try await $0.restoreArchive(archive) }
			}
		}

		private func mutate<Value: Sendable>(
			_ id: UUID, _ operation: @escaping @Sendable (RadarrClient) async throws -> Value
		) async throws -> Value {
			guard let session else { throw CancellationError() }
			return try await session.withMutation(isCurrent: { self.current && session.adminWrite == id }, operation)
		}

		private func save(_ value: ServerBackup.Schedule, id: UUID) async {
			guard let schedule, draft == value else { return }
			do {
				try await mutate(id) { try await $0.changeBackupSchedule(value, replacing: schedule) }
			} catch { problem = error is RadarrWriteError ? .uncertain : .changed }
			guard current else { return }
			await loadSchedule()
			if self.schedule != value && problem != .changed { problem = .uncertain }
		}

		private func remove(_ row: ServerBackup, id: UUID) async {
			do {
				try await mutate(id) { try await $0.removeBackup(row) }
			} catch { problem = error is RadarrWriteError ? .uncertain : .changed }
			guard current else { return }
			await loadRows()
			if stale || rows.contains(where: { $0.id == row.id }) { problem = .uncertain }
		}

		private func restore(_ id: UUID, operation: @escaping @Sendable (RadarrClient) async throws -> Void) async {
			do {
				guard let session, current else { return }
				try await session.withRestore(id, operation)
				message = "Restore accepted. Restart Radarr to finish applying the backup."
			} catch is RadarrWriteError {
				message = "Restore outcome unknown. Check Radarr before trying again. A restart may be needed."
			} catch { problem = .changed; return }
			guard current, session?.adminWrite == id else { return }
			reservation = id
			recovering = true
			job = nil
			stale = true
			schedule = nil
		}

		func reconnect(acknowledging acknowledgement: UUID? = nil) async {
			guard let session, current, !busy, let id = acknowledgementID, session.adminWrite == id,
				!recovering || session.canAcknowledgeRestore,
				acknowledgement == nil || acknowledgement == id else { return }
			busy = true
			defer { busy = false }
			problem = nil
			do {
				let status = try await session.withClient { try await $0.systemStatus() }
				guard status.appName == "Radarr", status.supportedBuild else { throw RadarrError.invalidResponse }
				guard current, !Task.isCancelled, session.adminWrite == id else { return }
				// The pre-restore process can still answer status requests until Radarr restarts.
				guard acknowledgement == id else {
					message = "Radarr is reachable. This does not confirm a restart or restore."
					return
				}
				stale = true
				schedule = nil
				await loadRows()
				guard current, !Task.isCancelled, session.adminWrite == id else { return }
				await loadSchedule()
				guard current, !Task.isCancelled, session.adminWrite == id else { return }
				recovering = false
				progressUnavailable = false
				job = nil
				message = "Recovery acknowledged. No request was repeated."
				release(id)
			} catch { problem = .connection }
		}

		func create() async {
			guard let session, available, review == nil, !Task.isCancelled else { return }
			let id = UUID()
			session.adminWrite = id
			busy = true
			defer {
				busy = false
				if reservation != id { release(id) }
			}
			job = nil
			message = nil
			problem = nil
			do {
				job = try await mutate(id) { try await $0.createServerBackup() }
			} catch is RadarrWriteError {
				progressUnavailable = true
				message = "Backup request outcome unknown. Check the command in Radarr."
			} catch { problem = .changed; return }
			guard current, session.adminWrite == id else { return }
			if job?.pending == true || progressUnavailable { reservation = id }
			if job?.pending != true { await loadRows() }
		}

		func checkCreation() async {
			guard let session, current, !busy, let id = reservation, session.adminWrite == id,
				let job, job.pending else { return }
			busy = true
			defer { busy = false }
			problem = nil
			do {
				let result = try await session.withClient { try await $0.backupProgress(job) }
				guard current, session.adminWrite == id else { return }
				self.job = result
				progressUnavailable = false
				if !result.pending {
					await loadRows()
					release(id)
				}
			} catch {
				guard current, !Task.isCancelled else { return }
				progressUnavailable = true
				problem = .uncertain
			}
		}
	}
}
