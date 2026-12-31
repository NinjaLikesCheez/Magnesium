import Common
import Foundation
import Observation
import RadarrAPI

extension MovieFiles {
	enum Problem: VisualError, Identifiable {
		case stale, unavailable, unsupported
		var id: Self { self }
		var title: String { "Movie files" }
		var systemName: String { "exclamationmark.triangle" }
		var subtitle: String {
			switch self {
			case .stale: "The movie or files changed. Close and refresh before reviewing again."
			case .unsupported: "Check the Radarr version and your permission to manage files."
			case .unavailable: "Couldn’t verify the current files. Check your connection and refresh."
			}
		}
	}

	enum Outcome: String {
		case corrected = "Correction verified"
		case absent = "No longer listed"
		case present = "Still listed"
		case changed = "File changed"
		case unknown = "Not verified"
	}

	@Observable @MainActor final class Model: Identifiable {
		private let detail: MovieDetail.Model
		private let session: RadarrSession
		private let deletionOwner = UUID()
		private var unresolvedDeletion: [MovieFile] = []
		private let movieRevision: UUID
		private let filesRevision: UUID
		private let diskRevision: UUID?
		let movie: MovieSummary
		let files: [MovieFile]
		var selection: Set<Int> = [] {
			didSet { if selection != oldValue { cancelReview() } }
		}
		private(set) var review: Set<Int>?
		let deletionWarning = "Radarr may also delete linked extras, including subtitles and metadata."
		private var activity: RadarrSession.ActivityRevision?
		var draft: FileCorrection?
		private(set) var options: FileOptions?
		private(set) var loading = false
		private(set) var busy = false
		private(set) var outcomes: [Int: Outcome] = [:]
		private var submitted: [MovieFile] = []
		private var correction: FileCorrection?
		private var latestMonitoring: Bool?
		var monitoring: String {
			guard let monitored = submitted.isEmpty ? movie.monitored : latestMonitoring else {
				return "Monitoring not verified"
			}
			return monitored ? "Monitored" : "Unmonitored"
		}
		var problem: Problem?

		init?(detail: MovieDetail.Model) {
			guard let session = detail.edits.session, session.edits === detail.edits,
				let movie = detail.movie.value?.summary, movie.monitored != nil,
				let files = detail.files.value, !files.isEmpty, Self.valid(files, movie.id),
				detail.files.problem == nil, detail.movie.problem == nil, !detail.edits.locationUnverified(movie.id)
			else { return nil }
			self.session = session
			self.detail = detail
			self.movie = movie
			self.files = files
			movieRevision = detail.movie.revision
			filesRevision = detail.files.revision
			diskRevision = detail.edits.diskRevisions[movie.id]
		}

		private static func valid(_ files: [MovieFile], _ movie: Int) -> Bool {
			Set(files.compactMap(\.id)).count == files.count && files.allSatisfy {
				$0.movieId == movie && (1...Int(Int32.max)).contains($0.id ?? 0)
			}
		}

		private var current: Bool {
			session.edits === detail.edits && detail.movie.revision == movieRevision && !detail.removed
				&& detail.edits.diskRevisions[movie.id] == diskRevision
				&& detail.files.revision == filesRevision && detail.movie.problem == nil && detail.files.problem == nil
		}

		func loadOptions() async {
			guard current, !loading else { return }
			loading = true
			defer { loading = false }
			options = try? await session.withClient { try await $0.fileOptions() }
		}

		func edit(_ id: Int) {
			guard !busy, submitted.isEmpty, let file = files.first(where: { $0.id == id }) else { return }
			selection = []
			cancelReview()
			draft = FileCorrection(file)
			activity = session.activityRevision
		}

		func save() async {
			guard let draft, let options, draft.valid(options) else { return }
			await submit([draft.original], change: draft, options: options)
		}

		func reviewDeletion() {
			guard !busy, submitted.isEmpty, draft == nil, !selection.isEmpty,
				selection.isSubset(of: files.compactMap(\.id)) else { return }
			review = selection
			activity = session.activityRevision
		}

		func cancelReview() {
			review = nil
			activity = nil
		}

		func confirmDeletion() async {
			guard let review, selection == review, draft == nil else { return }
			await submit(files.filter { review.contains($0.id ?? 0) }, change: nil, options: nil)
		}

		private func submit(_ rows: [MovieFile], change: FileCorrection?, options: FileOptions?) async {
			guard !busy, submitted.isEmpty, let activity else { return }
			let paths = rows.compactMap { $0.reviewedPath(in: movie.path) }
			guard paths.count == rows.count, current, activity == session.activityRevision,
				detail.edits.reserveFiles(movie.id, deleting: change == nil ? paths : [], owner: deletionOwner) else {
				problem = .stale
				return
			}
			busy = true
			defer {
				if submitted.isEmpty { detail.edits.retainFileDeletion(deletionOwner, unresolved: []) }
				detail.edits.releaseFiles(movie.id)
				busy = false
			}
			do {
				let fresh = try await session.withClient { [movie] client in
					let details = try await client.movie(movie.id)
					let files = try await client.movieFiles(movie.id)
					return (details.summary, files)
				}
				guard current, matches(fresh.0, fresh.1, rows) else { problem = .stale; return }
				let authorized: @MainActor @Sendable () -> Bool = { [self] in
					current && self.activity == activity && (change != nil || review == selection)
				}
				try await session.withMutation(activity: activity, isCurrent: authorized) { client in
					if let change {
						guard let options else { throw RadarrError.validation }
						try await client.correctFile(change, options: options)
					} else {
						try await client.deleteFiles(rows)
					}
				}
			} catch is RadarrWriteError {
				// An interrupted bulk delete can have applied only a prefix. Never repeat the write.
			} catch {
				switch error as? RadarrError {
				case .http(404), .http(405), .unauthorized: problem = .unsupported
				default: problem = error is CancellationError ? .stale : .unavailable
				}
				return
			}
			submitted = rows
			if change == nil { unresolvedDeletion = rows }
			correction = change
			cancelReview()
			await readBack()
		}

		private func matches(_ fresh: MovieSummary, _ disk: [MovieFile], _ rows: [MovieFile]) -> Bool {
			guard fresh.tmdbId == movie.tmdbId, fresh.movieFileId == movie.movieFileId, fresh.hasFile == movie.hasFile,
				fresh.monitored == movie.monitored, Self.valid(disk, movie.id),
				fresh.path.map({ Data($0.utf8) }) == movie.path.map({ Data($0.utf8) }) else { return false }
			return rows.allSatisfy { original in
				guard let file = disk.first(where: { $0.id == original.id }) else { return false }
				return file.sameFile(as: original) && file.indexerFlags == original.indexerFlags
					&& file.quality == original.quality && file.languages == original.languages && file.edition == original.edition
			}
		}

		func check() async {
			guard !busy, !submitted.isEmpty, detail.edits.reserveFiles(movie.id) else { return }
			busy = true
			defer { busy = false; detail.edits.releaseFiles(movie.id) }
			await readBack()
		}

		private func readBack() async {
			guard session.edits === detail.edits else { return }
			// Check Again needs its own snapshot: reconciliation advances the disk revision.
			let activity = session.activityRevision
			let diskBefore = detail.edits.diskRevisions[movie.id]
			let fresh = try? await session.withClient { [movie] in try await $0.movie(movie.id) }
			guard session.edits === detail.edits else { return }
			let disk = try? await session.withClient { [movie] in try await $0.movieFiles(movie.id) }
			guard session.edits === detail.edits else { return }
			let sameDisk = diskBefore == detail.edits.diskRevisions[movie.id]
			guard sameDisk, activity == session.activityRevision, !Task.isCancelled else {
				latestMonitoring = nil
				for id in submitted.compactMap(\.id) { outcomes[id] = .unknown }
				// Request a refresh without replacing newer local evidence.
				if sameDisk {
					detail.edits.reconcileFiles(movie.id, movie: nil, files: nil, deletion: correction == nil)
				}
				return
			}
			let verified = disk.flatMap { Self.valid($0, movie.id) ? $0 : nil }
			let sameMovie = fresh?.summary.tmdbId == movie.tmdbId
			latestMonitoring = sameMovie ? fresh?.summary.monitored : nil
			detail.edits.reconcileFiles(
				movie.id, movie: sameMovie ? fresh : nil, files: sameMovie ? verified : nil, deletion: correction == nil)
			for original in submitted {
				guard let id = original.id else { continue }
				guard let verified, let fresh, fresh.summary.tmdbId == movie.tmdbId else {
					outcomes[id] = .unknown
					continue
				}
				guard let file = verified.first(where: { $0.id == id }) else {
					outcomes[id] = correction == nil ? .absent : .changed
					continue
				}
				let sameFolder = fresh.summary.path.map { Data($0.utf8) } == movie.path.map { Data($0.utf8) }
				if !sameFolder || !file.sameFile(as: original) {
					outcomes[id] = .changed
				} else if let correction {
					outcomes[id] = correction.matches(file) ? .corrected : .unknown
				} else {
					outcomes[id] = .present
				}
			}
			if !unresolvedDeletion.isEmpty {
				unresolvedDeletion.removeAll { file in
					guard let id = file.id else { return false }
					return outcomes[id] == .absent || outcomes[id] == .present
				}
				detail.edits.retainFileDeletion(deletionOwner, unresolved: unresolvedDeletion.compactMap {
					$0.reviewedPath(in: movie.path)
				})
			}
		}
	}
}

private extension MovieFile {
	// Resolve only for exclusion. The preflight compares both original wire fields byte for byte.
	func reviewedPath(in folder: String?) -> String? {
		if let path, !path.isEmpty { return Self.absoluteFile(path) ? path : nil }
		guard let folder, let relativePath, !relativePath.isEmpty,
			!relativePath.hasPrefix("/"), !relativePath.hasPrefix("\\"), !relativePath.contains(":"),
			!relativePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
		let separator = folder.contains("\\") ? "\\" : "/"
		let prefix = folder.hasSuffix("/") || folder.hasSuffix("\\") ? folder : folder + separator
		guard !folder.isEmpty, !folder.hasSuffix(":"), Self.absoluteFile(prefix, folder: true) else { return nil }
		let resolved = prefix + relativePath
		return Self.absoluteFile(resolved) ? resolved : nil
	}

	static func absoluteFile(_ path: String, folder: Bool = false) -> Bool {
		guard path.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
		let value = path.replacingOccurrences(of: "\\", with: "/")
		let parts = value.components(separatedBy: "/")
		let start: Int
		if value.hasPrefix("//") {
			guard parts.count >= 5 else { return false }
			start = 2
		} else if path.hasPrefix("/") {
			start = 1
		} else {
			guard let drive = value.first, drive.isASCII, drive.isLetter,
				value.dropFirst().hasPrefix(":/") else { return false }
			start = 1
		}
		return parts.dropFirst(start).dropLast(folder ? 1 : 0).allSatisfy {
			!$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0 != "." && $0 != ".." && !$0.contains(":")
		}
	}
}
