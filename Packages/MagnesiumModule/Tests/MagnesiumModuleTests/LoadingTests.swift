import SwiftUI
import Testing

@testable import MagnesiumModule

@MainActor @Test(arguments: [320, 768])
func loadingRowsFitAndScale(width: Int) throws {
	for layout in [LoadingRows.Layout.poster, .transfer, .text] {
		func render(_ size: DynamicTypeSize) throws -> CGImage {
			let view = LoadingRows("Loading", layout: layout, count: 2)
				.environment(\.dynamicTypeSize, size)
				.frame(width: CGFloat(width))
			return try #require(ImageRenderer(content: view).cgImage)
		}
		let normal = try render(.large)
		let accessible = try render(.accessibility3)
		#expect(normal.width == width)
		#expect(accessible.height > normal.height)
	}
}
