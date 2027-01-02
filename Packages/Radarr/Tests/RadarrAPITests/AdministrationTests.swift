import Foundation
import Testing

@testable import RadarrAPI

@Suite(.tags(.radarrRecovery)) struct AdministrationTests {
	@Test(arguments: ["/backup/manual/../x.zip", "//host/backup/manual/x.zip", "/backup/manual/%2F.zip",
		"/backup/manual/x.zip?key=x", "/backup/manual/x.zip#x", "/backup/manual/x\\y.zip", "/other/manual/x.zip"])
	func invalidDownloadNeverAuthenticates(_ path: String) async throws {
		let spy = Spy(Data())
		let api = try client(spy)
		await #expect(throws: RadarrError.invalidURL) { _ = try await api.downloadBackup(path) }
		#expect(await spy.requests.isEmpty)
	}

	@Test func backupStaysWithinInstallation() async throws {
		let archive = Data([80, 75, 3, 4, 0, 255])
		let spy = Spy(archive, type: "application/zip")
		let api = try client(spy)
		let result = try await api.downloadBackup("/backup/manual/a.zip")
		#expect(result == archive)
		let download = try #require(await spy.requests.first)
		#expect(download.url?.path == "/media box/radarr/backup/manual/a.zip")
		let upload = Spy(Data(#"{"restartRequired":true}"#.utf8))
		try await client(upload).uploadBackup(archive)
		let request = try #require(await upload.requests.first)
		#expect(request.url?.path == "/media box/radarr/api/v3/system/backup/restore/upload")
		#expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
		#expect(request.httpBody?.range(of: archive) != nil)
		#expect(request.httpMethod == "POST")
	}

	@Test func restoreNeverReplaysAmbiguousReply() async throws {
		let spy = Spy(Data("{}".utf8))
		let api = try client(spy)
		await #expect(throws: RadarrWriteError.uncertain) { try await api.adminPost("system/backup/restore/5") }
		#expect(await spy.requests.count == 1)
	}

	@Test func crossPlatformPrefixes() {
		let old = RemoteMapping(id: 3, host: "box", remotePath: #"\\nas\share\"#, localPath: "/downloads/")
		var draft = RemoteMapping(host: "BOX", remotePath: "//nas/share/TV/", localPath: #"C:\Media\"#)
		#expect(old.valid && draft.valid)
		#expect(draft.conflicts(with: [old]))
		draft.remotePath = "//nas/shared/"
		#expect(!draft.conflicts(with: [old]))
		#expect(!old.conflicts(with: [old]))
		#expect(!old.hasClient(in: ["another"]))
		#expect(old.hasClient(in: ["BOX"]))
		draft.remotePath = "/a/../b"
		#expect(!draft.valid)
	}

	@Test(arguments: ["/", #"C:\"#, "d:/", #"\\nas\share\"#])
	func mappingRootsRoundTrip(_ root: String) async throws {
		let row = RemoteMapping(id: 3, host: "nas", remotePath: root, localPath: root)
		let spy = Spy(try JSONEncoder().encode(row))
		let api = try client(spy)
		var draft = row
		draft.id = 0
		_ = try await api.saveMapping(draft)
		_ = try await api.saveMapping(row)
		let requests = await spy.requests
		#expect(requests.compactMap(\.httpMethod) == ["POST", "PUT"])
		for request in requests {
			let body = try #require(request.httpBody)
			let sent = try JSONDecoder().decode(RemoteMapping.self, from: body)
			#expect(sent.samePaths(as: row))
		}
	}

	@Test(arguments: ["", " ", #"\"#, "//", "///", "//host", #"\\nas\"#, "//nas//share", "C:", "C:relative",
		"1:/", "C://", "/..", "/./x", #"C:\..\x"#, "D:/./", #"\\nas\share\.."#, "/\u{0}"])
	func invalidMappingPaths(_ path: String) {
		#expect(!RemoteMapping(host: "nas", remotePath: path, localPath: "/media").valid)
		#expect(!RemoteMapping(host: "nas", remotePath: "/media", localPath: path).valid)
	}

	@Test func mappingBoundaries() {
		let unix = RemoteMapping(id: 1, host: "box", remotePath: "/", localPath: "/media")
		let drive = RemoteMapping(id: 2, host: "box", remotePath: #"C:\"#, localPath: "/media")
		var draft = RemoteMapping(host: "BOX", remotePath: "c:/Downloads", localPath: "/media")
		#expect(draft.conflicts(with: [drive]))
		#expect(!draft.conflicts(with: [unix]))
		draft.remotePath = "D:/Downloads"
		#expect(!draft.conflicts(with: [drive]))
		draft.remotePath = "//nas/share"
		#expect(!draft.conflicts(with: [unix]))
		draft.remotePath = "/downloads-old"
		#expect(!draft.conflicts(with: [RemoteMapping(id: 3, host: "box", remotePath: "/downloads")]))
		draft.host = "other"
		#expect(!draft.conflicts(with: [unix]))
	}

	@Test func mappingRoutes() async throws {
		let row = RemoteMapping(id: 3, host: "nas", remotePath: #"D:\A\"#, localPath: "/incoming/")
		let spy = Spy(try JSONEncoder().encode(row))
		let api = try client(spy)
		var draft = row
		draft.id = 0
		_ = try await api.saveMapping(draft)
		_ = try await api.saveMapping(row)
		try await api.removeMapping(row.id)
		let requests = await spy.requests
		#expect(requests.compactMap(\.httpMethod) == ["POST", "PUT", "DELETE"])
		#expect(requests.compactMap(\.url?.lastPathComponent) == ["remotepathmapping", "3", "3"])
	}
}
