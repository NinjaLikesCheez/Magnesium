import Foundation
import RadarrAPI
import SwiftUI
import Testing

@testable import RadarrUI

private actor PolicyServer: RadarrTransport {
	let version: String
	let route: String
	var resource: [String: FilterValue]
	private(set) var writes: [String] = []
	private(set) var samples = 0
	let gate = AsyncStream.makeStream(of: Void.self)
	var hold = false
	var reject = false
	var lost = false
	var apply = true

	init(_ kind: MediaPolicy.Kind, version: String) throws {
		self.version = version
		route = "/movies/api/v3/config/" + kind.rawValue
		let json = switch kind {
		case .naming:
			#"""
			{"id":3,"renameMovies":true,"replaceIllegalCharacters":false,"colonReplacementFormat":"smart",
			"standardMovieFormat":"{Movie Title} ({Release Year})","movieFolderFormat":"{Movie Title} ({Release Year})"}
			"""#
		case .management:
			#"""
			{"id":1,"autoUnmonitorPreviouslyDownloadedMovies":false,"recycleBin":"","recycleBinCleanupDays":0,
			"downloadPropersAndRepacks":"doNotPrefer","createEmptyMovieFolders":false,"deleteEmptyFolders":false,
			"fileDate":"none","rescanAfterRefresh":"never","autoRenameFolders":false,"pathsDefaultStatic":false,
			"setPermissionsLinux":false,"chmodFolder":"755","chownGroup":"","skipFreeSpaceCheckWhenImporting":false,
			"minimumFreeSpaceWhenImporting":100,"copyUsingHardlinks":true,"useScriptImport":false,"scriptImportPath":"",
			"importExtraFiles":false,"extraFileExtensions":"srt","enableMediaInfo":true}
			"""#
		case .web:
			#"""
			{"id":1,"firstDayOfWeek":1,"calendarWeekColumnHeader":"ddd D/M","movieRuntimeFormat":"minutes",
			"shortDateFormat":"future","longDateFormat":"dddd, MMMM D YYYY","timeFormat":"HH:mm",
			"showRelativeDates":true,"enableColorImpairedMode":false,"movieInfoLanguage":-2,"uiLanguage":999,"theme":"auto"}
			"""#
		}
		resource = try JSONDecoder().decode([String: FilterValue].self, from: Data(json.utf8))
		resource["future"] = .object(["nested": .list([.null, .integer(9)])])
	}

	func pause() { hold = true }
	func decline() { reject = true }
	func timeout(apply: Bool) { lost = true; self.apply = apply }
	func drift() { resource["future"] = .flag(false) }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe(version: version).send(request) }
		var status = 200
		let data: Data
		if request.httpMethod != "GET" {
			writes.append((request.httpMethod ?? "") + " " + url.path)
			let body = try #require(request.httpBody)
			if !reject && apply { resource = try JSONDecoder().decode([String: FilterValue].self, from: body) }
			if lost { throw URLError(.timedOut) }
			status = reject ? 400 : 202
			data = body
		} else if url.path == route {
			data = try JSONEncoder().encode(resource)
		} else if url.path == "/movies/api/v3/language" {
			data = Data(#"[{"id":-2,"name":"Original"},{"id":0,"name":"Unknown"},{"id":1,"name":"English"}]"#.utf8)
		} else if url.path == route + "/examples" {
			samples += 1
			let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
			#expect(items.contains(URLQueryItem(name: "id", value: "3")))
			#expect(items.contains(URLQueryItem(name: "replaceIllegalCharacters", value: "false")))
			#expect(!items.contains { $0.name == "future" })
			let format = items.first { $0.name == "standardMovieFormat" }?.value ?? ""
			let example = format.contains("+") ? "Film + 2000" : "Old"
			if format.contains("+") { #expect(url.absoluteString.contains("%2B")) }
			if hold { hold = false; for await _ in gate.stream { break } }
			data = Data(#"{"movieExample":"\#(example)","movieFolderExample":"Film (2000)"}"#.utf8)
		} else { throw URLError(.unsupportedURL) }
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (data, response)
	}
}

@Suite @MainActor struct MediaPoliciesTests {
	private func load(_ kind: MediaPolicy.Kind, version: String = "7.1.2.11103") async throws
		-> (PolicyServer, MediaPolicies.Model) {
		let server = try PolicyServer(kind, version: version)
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: server)
		let setup = ConnectionForm.Model(session: session)
		setup.address = "https://server.invalid/movies"
		setup.secret = UUID().uuidString
		await setup.test()
		try #require(setup.save())
		let model = MediaPolicies.Model(session: session, kind: kind)
		await model.reload()
		try #require(model.editable)
		return (server, model)
	}

	@Test(arguments: ["6.4.4.10685", "7.1.2.11103"])
	func namingUsesFreshServerSamplesWithoutRenaming(version: String) async throws {
		let (server, model) = try await load(.naming, version: version)
		model.edit(.standardMovieFormat, "{Movie Title} ({Release Year}) {Bogus}")
		await model.preview()
		#expect(!model.canSave)
		#expect(await server.samples == 0)
		model.edit(.standardMovieFormat, "{Movie Title} + {Release Year} {Edition Tags}")
		#expect(!model.canSave)
		await model.preview()
		#expect(model.example?.movieExample == "Film + 2000")
		try #require(model.canSave)
		await model.save(review: model.review)
		#expect(model.saved)
		#expect(await server.writes == ["PUT /movies/api/v3/config/naming/3"])
	}

	@Test func fileOnlyTokensInFoldersCannotAuthorizeANamingSave() async throws {
		let (server, model) = try await load(.naming)
		model.edit(.movieFolderFormat, "{Movie Title} {Edition Tags}")
		await model.preview()
		#expect(model.invalid != nil)
		#expect(model.editable)
		#expect(await server.samples == 0)
		model.edit(.movieFolderFormat, "{Movie.CleanTitle} ({Release Year})")
		model.edit(.standardMovieFormat, "{Movie Title} ({Release Year}){ [Edition Tags]}")
		await model.preview()
		try #require(model.canSave)
		model.edit(.replaceIllegalCharacters, "true")
		#expect(model.example == nil)
		#expect(!model.canSave)
	}

	@Test func lateExampleCannotReplaceNewDraft() async throws {
		let (server, model) = try await load(.naming)
		await server.pause()
		let first = Task { await model.preview() }
		defer { server.gate.continuation.finish() }
		for _ in 0..<1000 {
			if await server.samples > 0 { break }
			try await Task.sleep(for: .milliseconds(1))
		}
		try #require(await server.samples == 1)
		model.edit(.standardMovieFormat, "{Movie Title} + {Release Year}")
		await model.preview()
		server.gate.continuation.finish()
		await first.value
		#expect(model.example?.movieExample == "Film + 2000")
	}

	@Test func concurrentWriterKeepsTheDraftWithoutSending() async throws {
		let (server, model) = try await load(.management)
		model.edit(.copyUsingHardlinks, "false")
		try #require(model.canSave)
		let other = UUID()
		model.session.adminWrite = other
		await model.save(review: model.review)
		#expect(model.session.adminWrite == other)
		#expect(await server.writes.isEmpty)
		model.session.adminWrite = nil
		#expect(model.canSave)
	}

	@Test func invalidPermissionsAndRejectedPathKeepEdits() async throws {
		let (server, model) = try await load(.management)
		model.edit(.setPermissionsLinux, "true")
		model.edit(.chmodFolder, "888")
		#expect(!model.canSave)
		model.edit(.chmodFolder, "775")
		model.edit(.recycleBin, "/movies/../trash")
		#expect(!model.canSave)
		model.edit(.recycleBin, "/trash")
		try #require(model.canSave)
		await server.decline()
		await model.save(review: model.review)
		#expect(model.problem == .rejected)
		#expect(model.value(.recycleBin) == "/trash")
		#expect(model.editable)
		#expect(await server.writes == ["PUT /movies/api/v3/config/mediamanagement/1"])
	}

	@Test(arguments: [true, false]) func readbackNeverReplays(apply: Bool) async throws {
		let (server, model) = try await load(.management)
		let before = await server.resource
		model.edit(.copyUsingHardlinks, "false")
		let token = model.review
		await server.timeout(apply: apply)
		await model.save(review: token)
		await model.save(review: token)
		#expect(model.saved == apply)
		#expect(!model.canSave)
		#expect(await server.writes == ["PUT /movies/api/v3/config/mediamanagement/1"])
		var expected = before
		if apply { expected["copyUsingHardlinks"] = .flag(false) }
		#expect(await server.resource == expected)
	}

	@Test func webDisplayKeepsUnknownValuesAndOriginalWithoutChangingTabs() async throws {
		let (server, model) = try await load(.web)
		let key = TabLayout.key(model.session.installationID)
		let tabs = UserDefaults.standard.data(forKey: key)
		#expect(model.languages(for: .uiLanguage).map(\.id) == [1])
		#expect(model.languages(for: .movieInfoLanguage).map(\.id) == [-2, 1])
		var expected = await server.resource
		model.edit(.showRelativeDates, "false")
		await model.save(review: model.review)
		expected["showRelativeDates"] = .flag(false)
		#expect(await server.resource == expected)
		#expect(await server.writes == ["PUT /movies/api/v3/config/ui/1"])
		#expect(UserDefaults.standard.data(forKey: key) == tabs)
		model.edit(.uiLanguage, "1")
		await server.decline()
		await model.save(review: model.review)
		#expect(model.problem == .rejected)
		#expect(model.value(.uiLanguage) == "1")
	}

	@Test func unsupportedChoicesAndOldBindingsCannotChangeReloadedSettings() async throws {
		let (_, model) = try await load(.web)
		let old = MediaPolicyEditor(model: model, name: "Sample").binding(.uiLanguage)
		old.wrappedValue = "-2"
		#expect(!model.canSave)
		old.wrappedValue = "1"
		try #require(model.canSave)
		await model.reload()
		old.wrappedValue = "1"
		#expect(!model.dirty)
		#expect(old.wrappedValue.isEmpty)
		model.edit(.firstDayOfWeek, "5")
		#expect(!model.canSave)
		model.edit(.firstDayOfWeek, "1")
		model.edit(.timeFormat, "unknown")
		#expect(!model.canSave)
	}

	@Test func invalidDiskLimitsAndRiskyModesPreventDispatch() async throws {
		let (server, model) = try await load(.management)
		for mode in ["6755", "000", "644", "7", "7777"] {
			model.edit(.chmodFolder, mode)
			#expect(!model.canSave)
		}
		model.edit(.chmodFolder, "0750")
		try #require(model.canSave)
		model.edit(.minimumFreeSpaceWhenImporting, "99")
		#expect(!model.canSave)
		model.edit(.minimumFreeSpaceWhenImporting, "100")
		model.edit(.recycleBinCleanupDays, "-1")
		#expect(!model.canSave)
		model.edit(.recycleBinCleanupDays, "0")
		model.edit(.recycleBin, "/")
		await model.save(review: model.review)
		#expect(await server.writes.isEmpty)
	}

	@Test func staleReviewAndServerDriftBlockWrite() async throws {
		let (server, model) = try await load(.web)
		model.edit(.uiLanguage, "1")
		let token = model.review
		model.edit(.theme, "dark")
		await model.save(review: token)
		await server.drift()
		await model.save(review: model.review)
		#expect(model.problem == .changed)
		#expect(await server.writes.isEmpty)
	}
}
