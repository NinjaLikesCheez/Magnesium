import Foundation
import Testing

@testable import RadarrAPI

@Suite struct MovieRemovalClientTests {
	private func removalSpy(
		folder: String = "/films/A", other: String? = "/films/AB", roots: [String] = ["/films"]
	) -> Spy {
		Spy { request in
			let url = try #require(request.url)
			let data: Data
			switch url.lastPathComponent {
			case "movie":
				var sibling: [String: Any] = ["id": 9, "title": "Aurora"]
				sibling["path"] = other
				data = try JSONSerialization.data(withJSONObject: [["id": 7, "title": "Harbor", "path": folder], sibling])
			case "rootfolder":
				let rows: [[String: Any]] = roots.enumerated().map {
					["id": $0.offset + 1, "path": $0.element, "accessible": true]
				}
				data = try JSONSerialization.data(withJSONObject: rows)
			case "editor": data = Data("{}".utf8)
			default: data = Data()
			}
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (data, response)
		}
	}

	@Test(arguments: [
		["/films/A/"], ["/films", "/films/A/"], ["/films", "/films/A/archive"], [], ["/films2"],
		["/films", "relative"], ["/films", "/films/"], ["/films", "/Films"]
	])
	func unsafeRootStopsDeletion(roots: [String]) async throws {
		let spy = removalSpy(roots: roots)
		let api = try client(spy)
		await #expect(throws: RadarrError.validation) {
			try await api.removeMovies([7], deleteFiles: true, addImportExclusion: true)
		}
		#expect(await spy.requests.map(\.httpMethod) == ["GET", "GET"])
	}

	@Test(arguments: [nil, "", "relative", "/films/A", "/films/a/", "/films/A/disc", "/films", "/films/X/../A",
		"/films//A", "/films/A ", "/films/A\u{0}", #"/films\A"#] as [String?], [false, true])
	func overlappingOrUnknownFolderStopsWholeRequest(other: String?, batch: Bool) async throws {
		let spy = removalSpy(other: other)
		let api = try client(spy)
		await #expect(throws: RadarrError.validation) {
			try await api.removeMovies(batch ? [7, 9] : [7], deleteFiles: true, addImportExclusion: false)
		}
		#expect(await spy.requests.allSatisfy { $0.httpMethod == "GET" })
	}

	@Test(arguments: ["/", "/films", "/films/../A", "films/A", "//films/A", " /films/A", "/films/A/."])
	func ambiguousTargetNeverDispatches(folder: String) async throws {
		let spy = removalSpy(folder: folder)
		let api = try client(spy)
		await #expect(throws: RadarrError.validation) {
			try await api.removeMovies([7], deleteFiles: true, addImportExclusion: false)
		}
		#expect(await spy.requests.allSatisfy { $0.httpMethod == "GET" })
	}

	@Test(arguments: [
		(#"D:\Films\A"#, "/Films/A/disc", [#"D:\Films"#]),
		("/Films/A", "D:/Films/A/disc", ["/Films"]),
		(#"D:\Films\A"#, #"D:\Films\B"#, [#"D:\Films"#, "/Films/A/disc"]),
		("/Films/A", "/Films/B", ["D:/Archive", "/Films"])
	])
	func mixedPathStylesBlockDeletion(folder: String, other: String, roots: [String]) async throws {
		let spy = removalSpy(folder: folder, other: other, roots: roots)
		let api = try client(spy)
		await #expect(throws: RadarrError.validation) {
			try await api.removeMovies([7], deleteFiles: true, addImportExclusion: false)
		}
		#expect(await spy.requests.map(\.httpMethod) == ["GET", "GET"])
	}

	@Test func mixedPathStylesBlockBatchEvenWithBothRoots() async throws {
		let spy = removalSpy(folder: #"D:\Films\A"#, other: "/Films/A/disc", roots: [#"D:\Films"#, "/Films"])
		let api = try client(spy)
		await #expect(throws: RadarrError.validation) {
			try await api.removeMovies([7, 9], deleteFiles: true, addImportExclusion: false)
		}
		#expect(await spy.requests.map(\.httpMethod) == ["GET", "GET"])
	}

	@Test func distinctWindowsDrivesAllowDeletion() async throws {
		let spy = removalSpy(folder: #"D:\Films\A"#, other: "E:/Films/A/disc", roots: ["D:/Films", #"E:\Films"#])
		try await client(spy).removeMovies([7, 9], deleteFiles: true, addImportExclusion: false)
		#expect(await spy.requests.map(\.httpMethod) == ["GET", "GET", "DELETE"])
	}

	@Test func driveAliasesCannotHideOverlap() async throws {
		let spy = removalSpy(folder: #"D:\Films\A"#, other: "d:/films/a/disc", roots: [#"D:\Films"#])
		let api = try client(spy)
		await #expect(throws: RadarrError.validation) {
			try await api.removeMovies([7], deleteFiles: true, addImportExclusion: false)
		}
		#expect(await spy.requests.allSatisfy { $0.httpMethod == "GET" })
	}

	@Test(arguments: [false, true], [false, true])
	func explicitChoices(deleteFiles: Bool, exclude: Bool) async throws {
		let single = removalSpy()
		try await client(single).removeMovies([7], deleteFiles: deleteFiles, addImportExclusion: exclude)
		let methods = deleteFiles ? ["GET", "GET", "DELETE"] : ["DELETE"]
		#expect(await single.requests.compactMap(\.httpMethod) == methods)
		let request = try #require(await single.requests.last)
		#expect(request.httpMethod == "DELETE")
		#expect(request.url?.path.hasSuffix("/radarr/api/v3/movie/7") == true)
		#expect(request.url?.query == "deleteFiles=\(deleteFiles)&addImportExclusion=\(exclude)")
		#expect(request.httpBody == nil)

		let batch = removalSpy()
		try await client(batch).removeMovies([9, 7], deleteFiles: deleteFiles, addImportExclusion: exclude)
		#expect(await batch.requests.compactMap(\.httpMethod) == methods)
		let editor = try #require(await batch.requests.last)
		#expect(editor.httpMethod == "DELETE")
		#expect(editor.url?.path.hasSuffix("/radarr/api/v3/movie/editor") == true)
		#expect(editor.url?.query == nil)
		#expect(editor.value(forHTTPHeaderField: "Content-Type") == "application/json")
		let json = try JSONSerialization.jsonObject(with: #require(editor.httpBody)) as? NSDictionary
		#expect(json == ["movieIds": [7, 9], "deleteFiles": deleteFiles, "addImportExclusion": exclude] as NSDictionary)
	}

	@Test func invalidSelectionNeverDispatches() async throws {
		let spy = Spy(Data())
		let api = try client(spy)
		for ids: Set<Int> in [[], [0], [1, -2], [Int.max]] {
			await #expect(throws: RadarrError.validation) {
				try await api.removeMovies(ids, deleteFiles: true, addImportExclusion: true)
			}
		}
		#expect(await spy.requests.isEmpty)
	}

	@Test(arguments: [200, 202, 204, 500])
	func unexpectedAcknowledgementIsUncertain(_ status: Int) async throws {
		for ids: Set<Int> in [[1], [1, 2]] {
			let spy = Spy(Data((status == 200 ? "[]" : (ids.count == 1 ? "" : "{}")).utf8), status: status)
			let api = try client(spy)
			await #expect(throws: RadarrWriteError.uncertain) {
				try await api.removeMovies(ids, deleteFiles: false, addImportExclusion: false)
			}
			#expect(await spy.requests.count == 1)
		}
	}
}
