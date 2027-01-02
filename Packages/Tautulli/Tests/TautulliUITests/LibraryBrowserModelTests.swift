import Foundation
import Testing

@testable import TautulliAPI
@testable import TautulliUI

@MainActor @Suite struct LibraryBrowserModelTests {
	private func page(_ keys: [Int]) throws -> BrowserPage<LibraryMedia> {
		let rows = keys.map { #"{"rating_key":\#($0),"media_type":"track","parent_rating_key":6}"# }
		let data = #"{"recordsFiltered":50000,"data":[\#(rows.joined(separator: ","))]}"#
		return try JSONDecoder().decode(BrowserPage<LibraryMedia>.self, from: Data(data.utf8))
	}

	@Test func partialPagesPreserveAlbum() async {
		let model = LibraryBrowserView.Model<LibraryMedia>()
		await model.load { _ in try page([1, 2]) }
		#expect(model.hasMore)
		await model.load { offset in
			#expect(offset == 2)
			return try page([2, 3])
		}
		#expect(model.rows.map(\.id) == ["1", "2", "3"])
		#expect(Set(model.rows.map(\.groupID)).count == 1)
		#expect(model.offset == 4)
	}

	@Test func editionsAreCandidatesButRemakesAreDistinct() throws {
		let data = #"""
			{"data":[{"rating_key":1,"title":"Harbor","year":1980,"edition_title":"Extended"},
			{"rating_key":2,"title":"Harbor","year":1980,"edition_title":"Original"},
			{"rating_key":3,"title":"Harbor","year":2025}]}
			"""#
		let page = try JSONDecoder().decode(BrowserPage<LibraryMedia>.self, from: Data(data.utf8))
		#expect(LibraryInventory.suspects(page.rows) == ["1", "2"])
	}

	@Test func cancelledInventoryDoesNotAppend() async {
		let model = LibraryBrowserView.Model<LibraryMedia>()
		await model.load { _ in try page([1]) }
		let task = Task {
			await model.load { _ in
				withUnsafeCurrentTask { $0?.cancel() }
				return try page([2])
			}
		}
		await task.value
		#expect(model.rows.map(\.id) == ["1"])
		#expect(model.problem == nil)
		#expect(!model.loading)
	}
}
