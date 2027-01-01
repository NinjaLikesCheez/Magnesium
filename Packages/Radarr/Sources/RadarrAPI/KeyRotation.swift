import Foundation

extension RadarrClient {
	/// Acceptance is not verification. The old key may stop working before even
	/// this response arrives, so never poll with it or resubmit the command.
	package func resetAPIKey() async throws {
		struct Receipt: Decodable, Sendable {
			let id: Int32
			let name: String
			let status: RadarrCommand.Status
		}
		let receipt: Receipt = try await post("command", body: ["name": "ResetApiKey"], expectedStatus: 201)
		guard receipt.id > 0, receipt.name == "ResetApiKey",
			[.queued, .started, .completed].contains(receipt.status) else { throw RadarrWriteError.uncertain }
	}
}
