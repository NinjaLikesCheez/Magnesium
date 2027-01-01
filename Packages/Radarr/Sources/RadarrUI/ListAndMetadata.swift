import Common
import CommonUI
import RadarrAPI
import SwiftUI

struct ListAndMetadata: View {
	let session: RadarrSession
	let name: String

	var body: some View {
		List {
			Section {
				NavigationLink("Import Lists") { ListServiceCatalog(session: session, kind: .importlist) }
				NavigationLink("Sync and Library Cleaning") { MetadataServiceSettings(session: session, kind: .importlist) }
				NavigationLink("List Exclusions") { ListExclusionEditor(session: session) }
			} header: { Text(verbatim: name).privacySensitive() }
			Section {
				NavigationLink("Metadata Consumers") { ListServiceCatalog(session: session, kind: .metadata) }
				NavigationLink("Metadata Source") { MetadataServiceSettings(session: session, kind: .metadata) }
			} footer: {
				Text("Movie data and artwork come from The Movie Database (TMDB). This app is not endorsed by TMDB.")
			}
		}
		.navigationTitle("Lists and Metadata")
		.id(session.generation)
	}

	struct PolicyReview {
		private(set) var value: String?
		var destructive: Bool { value == "removeAndKeep" || value == "removeAndDelete" || value == "keepAndUnmonitor" }
		private(set) var revision: UUID?
		mutating func stage(_ setting: String, revision: UUID? = nil) {
			value = setting
			self.revision = revision
		}
		mutating func cancel() { value = nil; revision = nil }
		mutating func take() -> String? {
			defer { cancel() }
			return value
		}
	}

	enum Problem: VisualError {
		case unavailable, changed, uncertain, failed
		var systemName: String { "exclamationmark.triangle" }
		var title: String {
			switch self {
			case .unavailable: "Settings unavailable"
			case .changed: "Check the reviewed settings"
			case .uncertain: "Change not confirmed"
			case .failed: "List sync failed"
			}
		}
		var subtitle: String {
			switch self {
			case .unavailable: "Radarr may not support this feature. Refresh to try reading again."
			case .changed: "Settings changed or Radarr rejected the request. Review the fields and refresh before retrying."
			case .uncertain: "Check Radarr before submitting again. The request was not repeated."
			case .failed: "Check Radarr’s command history. No new sync was requested."
			}
		}
	}

	@MainActor @Observable final class Model {
		let session: RadarrSession
		let generation: UUID
		var busy = false
		var problem: Problem?
		var message: String?
		private var token = UUID()
		private var visible = true
		var current: Bool { visible && generation == session.generation }
		var ready: Bool { current && !busy && session.adminWrite == nil && problem == nil }

		init(session: RadarrSession) {
			self.session = session
			generation = session.generation
		}

		func leave() { visible = false; token = UUID(); busy = false }
		func appear() { visible = true }

		var listSync: AdministrationSync.Track<ListServiceSync> { session.administrationSync.lists }

		func canChange(_ kind: ListService) -> Bool {
			ready && (kind != .importlist || listSync.available)
		}

		func syncLists(original: [String: FilterValue], lists: [ProviderResource], reviewed: UUID) async {
			let track = listSync
			guard canChange(.importlist), reviewed == track.revision else { return }
			let owner = UUID()
			let result: ListServiceSync? = await run(writing: true, authorize: {
				self.listSync === track && track.begin(reviewed, owner: owner)
			}, reconcile: { job, uncertain in
				track.finish(owner, command: job, uncertain: uncertain)
			}, { client in
				try await client.syncLists(original: original, lists: lists)
			})
			// The shared notice (not a view-local refresh error) owns acknowledgement.
			if current, track.acknowledgement == owner, problem == .uncertain { problem = nil }
			if let result, !result.active && result.state != .completed { problem = .failed }
		}

		func run<Value: Sendable>(
			writing: Bool = false, authorize: @escaping @MainActor @Sendable () -> Bool = { true },
			reconcile: (Value?, Bool) -> Void = { _, _ in },
			_ operation: @escaping @Sendable (RadarrClient) async throws -> Value
		) async -> Value? {
			guard current, !busy, !writing || ready else { return nil }
			busy = true
			problem = nil
			message = nil
			let attempt = UUID()
			token = attempt
			if writing { session.adminWrite = attempt }
			defer {
				if session.adminWrite == attempt { session.adminWrite = nil }
				if token == attempt { busy = false }
			}
			do {
				let value: Value
				if writing {
					let tags = session.tagRevision
					let quality = session.qualityRevision
					value = try await session.withMutation(isCurrent: { [weak self] in
						guard let self else { return false }
						return current && token == attempt && session.adminWrite == attempt
							&& tags == session.tagRevision && quality == session.qualityRevision && authorize()
					}, operation)
				} else {
					value = try await session.withClient(operation)
				}
				// Session reservations outlive the presenting view, unlike its UI result.
				reconcile(value, false)
				guard current, token == attempt, !writing || session.adminWrite == attempt else { return nil }
				return value
			} catch {
				reconcile(nil, error is RadarrWriteError)
				guard current, token == attempt, !writing || session.adminWrite == attempt else { return nil }
				if error is RadarrWriteError {
					problem = .uncertain
				} else if writing || error as? RadarrError == .validation {
					problem = .changed
				} else {
					problem = .unavailable
				}
				return nil
			}
		}
	}
}

struct ListServiceStatus: View {
	let model: ListAndMetadata.Model
	let refresh: () async -> Void

	var body: some View {
		if model.busy { ProgressView("Checking Radarr") }
		if let message = model.message { Text(message).privacySensitive() }
		if let problem = model.problem {
			ErrorPanelCard(error: problem, primaryButtonTitle: "Refresh and discard edits") { Task { await refresh() } }
		}
	}
}
