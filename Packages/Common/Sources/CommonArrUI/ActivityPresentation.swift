import SwiftUI

public struct ActivityBytes: Sendable {
	public let total: Int64?
	public let completed: Int64?

	public init(total: Double?, remaining: Double?) {
		guard let total, total >= 1, let bytes = Int64(exactly: total.rounded()) else {
			self.total = nil
			completed = nil
			return
		}
		self.total = bytes
		completed = remaining.flatMap { Int64(exactly: min(total, max(0, total - $0)).rounded()) }
	}
}

public struct ActivityPlaceholder: View {
	public init() {}
	public var body: some View {
		RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.15))
			.overlay { Image(systemName: "tray.and.arrow.down").font(.title2) }
	}
}

public struct ActivityRow<Cover: View, Content: View>: View {
	private let title: String
	private let subtitle: String?
	private let cover: () -> Cover
	private let content: () -> Content
	@Environment(\.dynamicTypeSize) private var size

	public init(
		title: String, subtitle: String?, @ViewBuilder cover: @escaping () -> Cover,
		@ViewBuilder content: @escaping () -> Content
	) {
		self.title = title
		self.subtitle = subtitle
		self.cover = cover
		self.content = content
	}

	public var body: some View {
		let layout =
			size.isAccessibilitySize
			? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 14))
		layout {
			cover().frame(width: 68, height: 102).accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 5) {
				Text(title).font(.headline).foregroundStyle(.primary).lineLimit(size.isAccessibilitySize ? nil : 2)
				if let subtitle {
					Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(size.isAccessibilitySize ? nil : 2)
				}
				content().font(.caption)
			}.frame(maxWidth: .infinity, alignment: .leading)
		}.padding(.vertical, 5).contentShape(Rectangle()).accessibilityElement(children: .combine)
	}
}

public struct ActivityHeader<Backdrop: View, Cover: View>: View {
	private let hero: MediaHero<Backdrop, Cover>

	public init(
		title: String, facts: [String?], overview: String? = nil,
		@ViewBuilder backdrop: @escaping () -> Backdrop, @ViewBuilder poster: @escaping () -> Cover
	) {
		hero = MediaHero(title: title, facts: facts, overview: overview, backdrop: backdrop, poster: poster)
	}

	public var body: some View {
		Section {
			hero.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
				#if !os(tvOS)
					.listRowSeparator(.hidden)
				#endif
		}
		#if os(iOS)
			.listSectionMargins(.horizontal, 0)
		#endif
	}
}

public struct ActivityFilters<Value: Equatable, Fields: View>: View {
	@Binding private var value: Value
	private let baseline: Value
	private let fields: (Binding<Value>) -> Fields
	@State private var presented = false
	@State private var draft: Value?

	public init(value: Binding<Value>, baseline: Value, @ViewBuilder fields: @escaping (Binding<Value>) -> Fields) {
		_value = value
		self.baseline = baseline
		self.fields = fields
	}

	public var body: some View {
		Button(
			"Filter and Sort",
			systemImage: value == baseline ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
		) {
			draft = value
			presented = true
		}
		.sheet(isPresented: $presented) {
			NavigationStack {
				Form {
					if let binding = Binding($draft) { fields(binding) }
				}
				.navigationTitle("Filter and Sort")
				#if os(iOS)
					.navigationBarTitleDisplayMode(.inline)
				#endif
				.toolbar {
					ToolbarItem(placement: .cancellationAction) {
						Button("Close", systemImage: "xmark") { presented = false }.labelStyle(.iconOnly)
					}
				}
				.safeAreaInset(edge: .bottom) {
					HStack(spacing: 16) {
						Button("Reset") { draft = baseline }.buttonStyle(.bordered)
						Button {
							if let draft { value = draft }; presented = false
						} label: {
							Text("Apply").frame(maxWidth: .infinity)
						}
						.buttonStyle(.borderedProminent)
					}.controlSize(.large).padding()
					#if os(tvOS)
						.background(.regularMaterial)
					#else
						.background(.bar)
					#endif
				}
			}
			#if os(iOS)
				.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
			#endif
		}
	}
}

public struct ActivitySortDirection: View {
	@Binding private var ascending: Bool
	public init(ascending: Binding<Bool>) { _ascending = ascending }
	public var body: some View {
		Picker("Direction", selection: $ascending) {
			Text("Ascending").tag(true)
			Text("Descending").tag(false)
		}.pickerStyle(.segmented)
	}
}
