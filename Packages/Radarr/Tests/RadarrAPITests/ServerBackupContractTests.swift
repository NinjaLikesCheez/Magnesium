import Foundation
import Testing

@testable import RadarrAPI

@Suite(.tags(.radarrRecovery)) struct ServerBackupContractTests {
	@Test func missingCreatedCommandIsUncertainWithoutReplay() async throws {
		let spy = Spy(Data(), status: 404)
		let api = try client(spy)
		await #expect(throws: RadarrWriteError.uncertain) { _ = try await api.createServerBackup() }
		let requests = await spy.requests
		#expect(requests.map(\.httpMethod) == ["POST"])
		#expect(requests.first?.url?.path == "/media box/radarr/api/v3/command")
	}

	@Test func rejectedCommandStaysRejected() async throws {
		let api = try client(Spy(Data(), status: 422))
		await #expect(throws: RadarrError.validation) { _ = try await api.createServerBackup() }
	}

	private func row(named name: String, size: Int = 4) throws -> ServerBackup {
		let data = try JSONSerialization.data(withJSONObject: [
			"id": 1, "name": name, "path": "/backup/manual/\(name)", "type": "manual", "size": size, "time": "now",
		])
		return try JSONDecoder().decode(ServerBackup.self, from: data)
	}

	@Test(arguments: [String(repeating: "a", count: 252) + ".zip", ".hidden.zip", "a~b.zip", "a/b.zip", "é.zip", "x.ZIP"])
	func invalidFilenameCannotAuthorizeDownload(_ name: String) async throws {
		let backup = try row(named: name)
		#expect(!backup.actionable)
		let spy = Spy(Data())
		let api = try client(spy)
		await #expect(throws: RadarrError.invalidURL) { _ = try await api.downloadBackup("/backup/manual/\(name)") }
		#expect(await spy.requests.isEmpty)
	}

	@Test func maximumFilenamePreservesSpacesAndInstallation() async throws {
		let name = String(repeating: "a", count: 247) + " 1-_.zip"
		let backup = try row(named: name)
		#expect(name.utf8.count == 255)
		#expect(backup.actionable)
		let spy = Spy(Data([80, 75, 3, 4]), type: "application/zip")
		_ = try await client(spy).downloadBackup("/backup/manual/\(name)")
		#expect(await spy.requests.first?.url?.path == "/media box/radarr/backup/manual/\(name)")
	}

	@Test func downloadUsesArchiveLimitAtTransport() async throws {
		struct Probe: RadarrTransport {
			func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
				Issue.record("Expected a bounded download")
				throw RadarrError.invalidResponse
			}

			func send(_ request: URLRequest, limit: Int) async throws -> (Data, URLResponse) {
				#expect(limit == BackupArchive.limit)
				return try await Spy(Data([80, 75, 3, 4]), type: "application/zip").send(request)
			}
		}
		let api = try RadarrClient(
			baseURL: #require(URL(string: "https://local.invalid")), apiKey: { "synthetic" }, transport: Probe())
		_ = try await api.downloadBackup("/backup/manual/a.zip")
	}

	@Test(arguments: [BackupArchive.limit, BackupArchive.limit + 1])
	func downloadSizeBoundary(_ size: Int) async throws {
		let backup = try row(named: "a.zip", size: size)
		let listing = #"[{"id":1,"name":"a.zip","path":"/backup/manual/a.zip","type":"manual","size":\#(size),"time":"now"}]"#
		let spy = Spy(Data(listing.utf8))
		let api = try client(spy)
		// At the inclusive limit the download reaches the spy, whose response is not a ZIP.
		let expected: RadarrError = size == BackupArchive.limit ? .invalidResponse : .validation
		await #expect(throws: expected) { _ = try await api.backupContents(backup) }
		#expect(await spy.requests.count == (size == BackupArchive.limit ? 2 : 1))
	}
}
