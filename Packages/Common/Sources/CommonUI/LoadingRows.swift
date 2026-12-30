import SwiftUI

/// Reserve the shape of the first rows without exposing fake content or controls.
public struct LoadingRows: View {
	public enum Layout { case poster, transfer, text }
	private let label: Text
	private let layout: Layout
	private let count: Int
	@Environment(\.dynamicTypeSize) private var size

	public init(_ label: LocalizedStringKey, layout: Layout = .text, count: Int = 3) {
		self.init(Text(label), layout: layout, count: count)
	}

	public init(_ label: Text, layout: Layout, count: Int) {
		self.label = label
		self.layout = layout
		self.count = count
	}

	public var body: some View {
		VStack(spacing: 0) {
			ForEach(0..<count, id: \.self) { index in
				let arrangement =
					size.isAccessibilitySize
					? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 14))
				arrangement {
					if layout == .poster {
						RoundedRectangle(cornerRadius: 10).fill(.quaternary).frame(width: 68, height: 102)
					}
					VStack(alignment: .leading, spacing: size.isAccessibilitySize ? 10 : 5) {
						Text(verbatim: index.isMultiple(of: 2) ? "A longer title here" : "A short title").font(.headline)
						if layout == .transfer { Capsule().fill(.quaternary).frame(height: 4) }
						Text(verbatim: "Additional information").font(.subheadline)
						if layout != .text { Text(verbatim: "Status here").font(.subheadline) }
					}
					.lineLimit(1).redacted(reason: .placeholder)
					.frame(maxWidth: .infinity, alignment: .leading)
				}.padding(.vertical, 10)
				if index + 1 < count { Divider() }
			}
		}
		.accessibilityElement(children: .ignore).accessibilityLabel(label)
		.allowsHitTesting(false)
	}
}
