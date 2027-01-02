import Common
import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor BackupSpy: RadarrTransport {
	var rows = "[]"
	private(set) var operations: [String] = []
	private(set) var preserved = false
	private var interval = 3
	private var archive: Data?
	private var lostRoute: String?

	func loseReply(on route: String?) { lostRoute = route }

	func provide(_ data: Data) { archive = data }

	func inventory(_ name: String, size: Int) {
		rows = #"""
		[{"id":9,"name":"\#(name)","path":"/backup/manual/\#(name)","type":"manual",
		"size":\#(size),"time":"2026-01-01T10:00:00Z"}]
		"""#
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		let method = request.httpMethod ?? ""
		let route = url.path.components(separatedBy: "/api/v3/").last ?? ""
		if method != "GET" { operations.append("\(method) \(route)") }
		if route == lostRoute { throw URLError(.timedOut) }
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		var status = 200
		let body: String
		switch route {
		case "history/failed/7": body = "{}"
		case "system/backup": body = rows
		case "/movies/backup/manual/item.zip":
			guard let archive else { throw URLError(.networkConnectionLost) }
			let reply = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (archive, reply)
		case "config/host", "config/host/1":
			if method == "PUT" {
				let raw = try #require(request.httpBody)
				let fields = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
				preserved = fields?["future"] as? [Bool] == [true] && fields?["apiKey"] == nil
				interval = try #require(fields?["backupInterval"] as? Int)
				status = 202
			}
			body = #"""
			{"id":1,"backupInterval":\#(interval),"backupRetention":30,"future":[true],"apiKey":null,
			"port":7878,"sslPort":9898,"enableSsl":false,"bindAddress":"*","proxyPort":8080,"proxyEnabled":false,
			"proxyType":"http","proxyBypassLocalAddresses":false,"authenticationMethod":"forms",
			"authenticationRequired":"enabled","analyticsEnabled":false,"launchBrowser":false,"logSizeLimit":1,
			"updateAutomatically":false,"trustCgnatIpAddresses":false,"updateMechanism":"builtIn",
			"certificateValidation":"enabled","backupFolder":"Backups"}
			"""#
		case "command":
			status = 201
			body = #"{"name":"Backup","id":5,"status":"queued"}"#
		case "command/5": body = #"{"name":"Backup","id":5,"status":"completed","result":"successful"}"#
		case "system/backup/9":
			rows = "[]"
			body = "{}"
		case "system/backup/restore/9": body = #"{"restartRequired":true}"#
		case "system/backup/restore/upload": throw URLError(.timedOut)
		default: throw URLError(.networkConnectionLost)
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite(.tags(.radarrRecovery)) @MainActor struct BackupRecoveryTests {
	private let spy: BackupSpy
	private let session: RadarrSession

	init() {
		let spy = BackupSpy()
		self.spy = spy
		session = RadarrSession(installationID: UUID(), store: InMemoryKeychain(), transport: spy)
	}

	private let zip = Data(base64Encoded:
		"UEsDBBQAAAAAAK6mn11HcqcICQAAAAkAAAAKAAAAY29uZmlnLnhtbDxDb25maWcvPlBLAQIUAxQAAAAAAK6mn11H" +
		"cqcICQAAAAkAAAAKAAAAAAAAAAAAAACAAQAAAABjb25maWcueG1sUEsFBgAAAAABAAEAOAAAADEAAAAAAA==") ?? Data()

	private func configured() async throws -> BackupRecovery.Model {
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		let model = session.backupRecovery
		await spy.inventory("item.zip", size: zip.count)
		await model.refresh()
		return model
	}

	@Test(arguments: [true, false])
	func restoreBlocksLibraryWritesAcrossCredentialRepair(lostReply: Bool) async throws {
		let model = try await configured()
		let row = try #require(model.rows.first)
		if lostReply { await spy.loseReply(on: "system/backup/restore/9") }
		model.prepare(.restore(row))
		let review = try #require(model.review)
		await model.confirm(review.id)
		try #require(model.recovering)
		await expectLibraryBlocked()

		let editor = ConnectionForm.Model(session: session)
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		let reopened = session.backupRecovery
		#expect(!model.current)
		#expect(reopened.recovering)
		#expect(session.adminWrite == review.id)
		await reopened.reconnect()
		await expectLibraryBlocked()
		#expect(await spy.operations == ["POST system/backup/restore/9"])
		await reopened.reconnect(acknowledging: review.id)
		#expect(reopened.available)
		try await session.withMutation { try await $0.markFailed(historyID: 7) }
		#expect(await spy.operations.count == 2)
	}

	@Test func restoreDuringCredentialsRevokesPendingWrite() async throws {
		let model = try await configured()
		model.select(zip, named: "local.zip")
		let review = try #require(model.review)
		session.mutationCredentialWait = { @MainActor [session] in
			session.mutationCredentialWait = nil
			await model.confirm(review.id)
		}
		defer { session.mutationCredentialWait = nil }
		await expectLibraryBlocked()
		#expect(model.recovering)
		#expect(await spy.operations == ["POST system/backup/restore/upload"])
	}

	private func expectLibraryBlocked() async {
		do {
			try await session.withMutation { try await $0.markFailed(historyID: 7) }
			Issue.record("Library write was not blocked during recovery")
		} catch is CancellationError {
			// The request was stopped before handing off to transport.
		} catch { Issue.record(error) }
	}

	@Test func uploadRequiresConfirmationAndTimeoutNeverReplays() async throws {
		let model = try await configured()
		model.select(zip, named: "local.zip")
		let review = try #require(model.review)
		#expect(await spy.operations.isEmpty)
		await model.confirm(review.id)
		#expect(model.review == nil)
		#expect(model.recovering)
		await model.confirm(review.id)
		await model.reconnect()
		#expect(await spy.operations == ["POST system/backup/restore/upload"])
		#expect(session.adminWrite == review.id)
		await spy.loseReply(on: "system/status")
		await model.reconnect(acknowledging: review.id)
		#expect(session.adminWrite == review.id)
		await spy.loseReply(on: nil)
		await model.reconnect(acknowledging: review.id)
		#expect(session.adminWrite == nil)
		#expect(model.available)
	}

	@Test func cancelledAndMalformedSelectionsCannotAuthorizeUpload() async throws {
		let model = try await configured()
		model.select(zip, named: "local.zip")
		let review = try #require(model.review)
		model.clearFiles()
		await model.confirm(review.id)
		model.select(Data(zip.dropLast()), named: "local.zip")
		#expect(model.review == nil)
		#expect(model.problem == .archive)
		#expect(await spy.operations.isEmpty)
	}

	@Test(arguments: [true, false])
	func staleIDCannotAuthorizeRemovalOrRestore(restore: Bool) async throws {
		let model = try await configured()
		let row = try #require(model.rows.first)
		model.prepare(restore ? .restore(row) : .remove(row))
		let review = try #require(model.review)
		await spy.inventory("other.zip", size: zip.count)
		await model.confirm(review.id)
		#expect(await spy.operations.isEmpty)
	}

	@Test(arguments: ["../item.zip", "item%2fother.zip", "item.zip?query", "item\\name.zip"])
	func unsafeNamesAreNotActionable(_ name: String) async throws {
		let model = try await configured()
		await spy.inventory(name, size: zip.count)
		await model.refresh()
		#expect(model.rows.first?.actionable != true)
	}

	@Test func exportCancellationDropsContentsWithoutWriting() async throws {
		let model = try await configured()
		await spy.provide(zip)
		let row = try #require(model.rows.first)
		model.prepare(.download(row))
		let review = try #require(model.review)
		await model.confirm(review.id)
		#expect(model.export?.data.count == zip.count)
		model.clearFiles()
		#expect(model.export == nil)
		#expect(model.review == nil)
		#expect(await spy.operations.isEmpty)
	}

	@Test func existingRestoreAndRemovalAreDistinctReviewedActions() async throws {
		let model = try await configured()
		let row = try #require(model.rows.first)
		model.prepare(.restore(row))
		let restore = try #require(model.review)
		#expect(await spy.operations.isEmpty)
		await model.confirm(restore.id)
		#expect(model.recovering)
		model.clearFiles()
		let reopened = session.backupRecovery
		await reopened.refresh()
		await reopened.reconnect()
		#expect(reopened.recovering)
		#expect(session.adminWrite == restore.id)
		await reopened.create()
		await reopened.reconnect(acknowledging: UUID())
		#expect(session.adminWrite == restore.id)
		await reopened.reconnect(acknowledging: restore.id)
		#expect(session.adminWrite == nil)
		model.prepare(.remove(row))
		let remove = try #require(model.review)
		#expect(await spy.operations == ["POST system/backup/restore/9"])
		await model.confirm(remove.id)
		#expect(model.rows.isEmpty)
		#expect(await spy.operations == ["POST system/backup/restore/9", "DELETE system/backup/9"])
	}

	@Test func competingAdminWriteAndReplacementInvalidateReview() async throws {
		let model = try await configured()
		model.select(zip, named: "local.zip")
		let first = try #require(model.review)
		let owner = UUID()
		session.adminWrite = owner
		await model.confirm(first.id)
		#expect(session.adminWrite == owner)
		session.adminWrite = nil
		model.select(zip, named: "local.zip")
		let next = try #require(model.review)
		session.invalidateForRemoval(removed: true)
		await model.confirm(next.id)
		#expect(await spy.operations.isEmpty)
	}

	@Test func interruptedDownloadDoesNotOfferExportOrRestore() async throws {
		let model = try await configured()
		let row = try #require(model.rows.first)
		model.prepare(.download(row))
		let review = try #require(model.review)
		await model.confirm(review.id)
		#expect(model.export == nil)
		#expect(model.problem == .transfer)
		#expect(await spy.operations.isEmpty)
	}

	@Test func lostCreationReplyNeedsExplicitResolution() async throws {
		let model = try await configured()
		await spy.loseReply(on: "command")
		await model.create()
		let owner = try #require(session.adminWrite)
		await session.backupRecovery.refresh()
		await session.backupRecovery.create()
		#expect(session.adminWrite == owner)
		#expect(await spy.operations == ["POST command"])
		await model.reconnect(acknowledging: owner)
		#expect(model.available)
	}

	@Test func replacementInvalidatesRecoveryWithoutReleasingAnotherOwner() async throws {
		let model = try await configured()
		model.select(zip, named: "local.zip")
		let review = try #require(model.review)
		await model.confirm(review.id)
		session.invalidateForRemoval(removed: true)
		#expect(session.backupRecovery !== model)
		let owner = UUID()
		session.adminWrite = owner
		await model.reconnect(acknowledging: review.id)
		#expect(session.adminWrite == owner)
	}

	@Test func schedulePreservesUnrelatedFieldsAndTracksCreation() async throws {
		let model = try await configured()
		#expect(!ServerBackup.Schedule(interval: 0, retention: 30).valid)
		#expect(!ServerBackup.Schedule(interval: 8, retention: 30).valid)
		#expect(!ServerBackup.Schedule(interval: 1, retention: 91).valid)
		#expect(!ServerBackup.Schedule(interval: 1, retention: 0).valid)
		model.draft.interval = 7
		model.prepare(.schedule(model.draft))
		let review = try #require(model.review)
		await model.confirm(review.id)
		#expect(await spy.preserved)
		#expect(model.schedule?.interval == 7)
		await model.create()
		let owner = try #require(session.adminWrite)
		model.clearFiles()
		await session.backupRecovery.refresh()
		await session.backupRecovery.create()
		await spy.loseReply(on: "command/5")
		await session.backupRecovery.checkCreation()
		#expect(session.adminWrite == owner)
		#expect(model.job?.pending == true)
		await spy.loseReply(on: nil)
		await model.checkCreation()
		#expect(session.adminWrite == nil)
		#expect(model.job?.status == .completed)
		#expect(await spy.operations == ["PUT config/host/1", "POST command"])
	}
}
