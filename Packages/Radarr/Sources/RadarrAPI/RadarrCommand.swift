import Foundation

/// Closed set: never interpret a server-provided name or an empty selection as a command.
package enum CommandRequest: Hashable, Sendable {
	case moviesSearch(Set<Int>)
	case missingMoviesSearch
	case cutoffUnmetMoviesSearch
	case refreshCollections

	fileprivate var name: String {
		switch self {
		case .moviesSearch: "MoviesSearch"
		case .missingMoviesSearch: "MissingMoviesSearch"
		case .cutoffUnmetMoviesSearch: "CutoffUnmetMoviesSearch"
		case .refreshCollections: "RefreshCollections"
		}
	}

	fileprivate struct Payload: Encodable {
		let name: String
		let movieIds: [Int]?
	}

	fileprivate func payload() throws -> Payload {
		if case .moviesSearch(let ids) = self {
			guard !ids.isEmpty, ids.allSatisfy({ $0 > 0 && Int32(exactly: $0) != nil }) else {
				throw RadarrError.validation
			}
			return Payload(name: name, movieIds: ids.sorted())
		}
		return Payload(name: name, movieIds: nil)
	}
}

package struct RadarrCommand: Equatable, Sendable {
	package enum Status: String, Decodable, Sendable {
		case queued, started, completed, failed, aborted, cancelled, orphaned
	}

	package let id: Int
	package let status: Status

	fileprivate init?(_ resource: CommandResource, matching request: CommandRequest) {
		guard resource.id > 0, resource.name == request.name else { return nil }
		if request == .refreshCollections, resource.body?.collectionIds?.isEmpty == false { return nil }
		if case .moviesSearch(let ids) = request {
			guard let returned = resource.body?.movieIds, Set(returned) == ids else { return nil }
		}
		id = Int(resource.id)
		status = resource.status == .completed && resource.result == .unsuccessful ? .failed : resource.status
	}
}

private struct CommandResource: Decodable, Sendable {
	struct Body: Decodable { let movieIds, collectionIds: [Int]? }
	enum Result: String, Decodable { case successful, unsuccessful, unknown }
	let id: Int32
	let name: String
	let body: Body?
	let status: RadarrCommand.Status
	let result: Result?
}

extension RadarrClient {
	package func submit(_ request: CommandRequest) async throws -> RadarrCommand {
		let resource: CommandResource
		do {
			let expectedStatus = request == .refreshCollections ? 201 : nil
			resource = try await post("command", body: request.payload(), expectedStatus: expectedStatus)
		} catch RadarrError.http(404) {
			// StartCommand calls Created(id) *after* Push. A missing resource is not a rejection.
			throw RadarrWriteError.uncertain
		}
		guard let command = RadarrCommand(resource, matching: request) else { throw RadarrWriteError.uncertain }
		return command
	}

	package func command(_ id: Int, matching request: CommandRequest) async throws -> RadarrCommand {
		guard id > 0, Int32(exactly: id) != nil else { throw RadarrError.validation }
		let resource: CommandResource = try await get("command/\(id)")
		guard let command = RadarrCommand(resource, matching: request), command.id == id else {
			throw RadarrError.invalidResponse
		}
		return command
	}

	/// Radarr 7's RemoveIfQueued returns conflict if execution won the race.
	package func cancel(_ command: RadarrCommand) async throws {
		guard command.status == .queued else { throw RadarrError.validation }
		try await delete("command/\(command.id)", expectedStatus: 200)
	}
}
