import Common
import Foundation
import Observation
import TautulliAPI

extension ReportsView {
	@MainActor @Observable
	final class Model {
		enum Action: String {
			case libraries = "Loading libraries"
			case fields = "Loading fields"
			case create = "Starting server export"
			case check = "Checking server export"
			case download = "Downloading metadata"
			case usage = "Reading recent plays"
		}

		enum Error: VisualError, Hashable, Identifiable {
			case unknown, failed, unavailable, large
			var id: Self { self }
			var title: String { "Reports" }
			var systemName: String { "exclamationmark.triangle" }
			var subtitle: String {
				switch self {
				case .unknown: "The export may have started. Check Tautulli before starting another."
				case .failed: "Tautulli could not finish this export."
				case .unavailable: "Could not prepare or verify this report. Nothing was shared."
				case .large: "The file exceeds the download limit or reported size. Check the original in Tautulli."
				}
			}
		}

		var metadata = false
		var minimum = 0
		var libraries: [BrowserLibrary] = []
		var libraryID = ""
		var library: BrowserLibrary? { libraries.first { $0.id == libraryID } }
		var available: Set<String> = []
		var selected: Set<String> = []
		var action: Action?
		var problem: Error?
		var job: ReportJob?
		var status: ReportStatus?
		var file: ReportFile?
		private let operations: ServerOperations
		private var trackedAttempt: UUID?
		var reservation: UUID? { trackedAttempt ?? operations.exportReservation }
		var uncertain: Bool { operations.exportReservation != nil && job == nil }
		var submitting: Bool { operations.submitting }

		init(operations: ServerOperations) { self.operations = operations }

		var selection: ReportSelection? {
			guard let library, let section = Int(library.id), !selected.isEmpty, selected.isSubset(of: available)
			else { return nil }
			return ReportSelection(section: section, kind: library.kind, fields: selected)
		}

		func choose(_ id: String) {
			guard job == nil, !uncertain, action == nil else { return }
			libraryID = id
			available = []
			selected = []
			if library != nil { action = .fields }
		}

		func reset(_ attempt: UUID) {
			guard !submitting, reservation == attempt else { return }
			job = nil
			status = nil
			trackedAttempt = nil
			if operations.exportReservation == attempt { operations.exportReservation = nil }
		}

		private func create(client: TautulliClient, valid: @MainActor () -> Bool) async throws {
			guard let selection, let library, job == nil, !uncertain, !submitting else { return }
			operations.submitting = true
			defer { operations.submitting = false }
			let rows = try await client.reportLibraries(authorized: valid)
			guard rows.contains(where: { $0.id == library.id && $0.title == library.title && $0.kind == library.kind })
			else { throw ReportFailure.invalid }
			let attempt = UUID()
			let receipt = try await client.startReport(selection) {
				guard valid(), self.selection == selection, self.operations.exportReservation == nil else { return false }
				self.operations.exportReservation = attempt
				return true
			}
			guard valid() else { return }
			trackedAttempt = attempt
			job = receipt
			action = .check
		}

		private func check(client: TautulliClient, valid: @MainActor () -> Bool) async throws {
			guard let job else { return }
			let result = try await client.reportStatus(job, authorized: valid)
			guard valid(), job == self.job else { return }
			status = result
			if result == .failed { problem = .failed }
		}

		func run(_ operation: Action, client: TautulliClient, current: @escaping @MainActor () -> Bool) async {
			let valid: @MainActor () -> Bool = { !Task.isCancelled && current() && self.action == operation }
			guard valid() else { return }
			defer { if !Task.isCancelled && action == operation { action = nil } }
			do {
				switch operation {
				case .libraries:
					let rows = try await client.reportLibraries(authorized: valid)
					guard valid() else { return }
					libraries = rows
					libraryID = ""
					available = []
					selected = []
				case .fields:
					guard let library else { return }
					let fields = try await client.reportFields(kind: library.kind, authorized: valid)
					guard valid(), libraryID == library.id else { return }
					available = fields
					selected = fields.intersection(["title"])
				case .create:
					try await create(client: client, valid: valid)
				case .check:
					try await check(client: client, valid: valid)
				case .download:
					guard let job else { return }
					let data = try await client.downloadReport(job, authorized: valid)
					guard valid(), job == self.job else { return }
					file = try ReportFile(data: data, metadata: true)
				case .usage:
					let rows = try await client.reportPlays(authorized: valid)
					guard valid() else { return }
					file = try ReportFile(data: Self.csv(rows, minimum: minimum), metadata: false)
				}
			} catch ReportFailure.tooLarge {
				if valid() { problem = .large }
			} catch {
				if valid() { problem = uncertain ? .unknown : .unavailable }
			}
		}

		static func csv(_ rows: [Play], minimum: Int) -> Data {
			var result = "Title,Percent complete\r\n"
			for play in rows {
				guard let percent = play.percent, percent >= minimum else { continue }
				result += "\(cell(play.title)),\(percent)\r\n"
			}
			return Data(result.utf8)
		}

		static func cell(_ text: String) -> String {
			// Prefix every text cell, including invisible whitespace and full-width formula variants.
			let line = text.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ")
			return "\"'" + line.replacingOccurrences(of: "\"", with: "\"\"") + "\""
		}
	}
}
