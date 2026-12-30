import CommonArrUI
import SonarrAPI
import SwiftUI

extension QueueEntry {
	var artworkID: Int? {
		guard let key = series?.id ?? seriesId, key > 0 else { return nil }
		return key
	}
	var heading: String { series?.title ?? title ?? "Unmatched release" }
	var downloadSize: Int64? {
		guard let size, size >= 1 else { return nil }
		return Int64(exactly: size.rounded())
	}
	var downloadedBytes: Int64? {
		guard let size, downloadSize != nil, let sizeleft else { return nil }
		return Int64(exactly: min(size, max(0, size - sizeleft)).rounded())
	}
	var downloadMessages: [String] {
		let notices = (statusMessages ?? []).map { notice in
			([notice.title].compactMap { $0 } + (notice.messages ?? [])).filter { !$0.isEmpty }.joined(separator: "\n")
		}
		let messages = ([errorMessage].compactMap { $0 } + notices).filter { !$0.isEmpty }
		guard messages.isEmpty else { return messages }
		if status == "downloadClientUnavailable" { return ["The download client is unavailable."] }
		switch trackedDownloadState {
		case "importBlocked": return ["Sonarr couldn’t import this download."]
		case "failedPending", "failed": return ["Sonarr reported a failed download."]
		default: return []
		}
	}
	var needsAttention: Bool {
		status == "failed" || status == "warning" || trackedDownloadStatus == "warning"
			|| trackedDownloadStatus == "error" || !downloadMessages.isEmpty
	}
	var downloadFacts: [String] {
		let qualityName = quality?.quality?.name
		return [context, context == qualityName ? nil : qualityName, downloadClient].compactMap { $0 }
			.filter { !$0.isEmpty && $0 != heading }
	}
	var context: String? {
		if let episode { return episode.activityTitle(type: series?.seriesType) }
		if let seasonNumber { return seasonNumber == 0 ? "Specials" : "Season \(seasonNumber)" }
		return artworkID == nil ? "Unmatched release" : quality?.quality?.name
	}
}
extension Episode {
	func activityTitle(type: String?) -> String {
		[numbering(type: type), title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
	}
}

struct ActivityCover: View {
	let id: Int?
	let library: Library
	var body: some View {
		if let id {
			Poster(id: id, library: library)
		} else {
			RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.15))
				.overlay { Image(systemName: "tray.and.arrow.down").font(.title2) }
		}
	}
}

struct ActivityRow<Content: View>: View {
	let id: Int?
	let library: Library
	let title: String
	let subtitle: String?
	@ViewBuilder let content: () -> Content
	@Environment(\.dynamicTypeSize) private var size
	var body: some View {
		let layout =
			size.isAccessibilitySize
			? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 14))
		layout {
			ActivityCover(id: id, library: library).frame(width: 68, height: 102).accessibilityHidden(true)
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

struct ActivityHeader: View {
	let id: Int?
	let library: Library
	let title: String
	let facts: [String?]
	var overview: String?
	@State private var artwork: CGImage?
	@Environment(\.scenePhase) private var phase
	var body: some View {
		Section {
			MediaHero(title: title, facts: facts, overview: overview) {
				if let artwork { Image(decorative: artwork, scale: 1).resizable().scaledToFill() }
			} poster: {
				ActivityCover(id: id, library: library)
			}
			.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
			#if !os(tvOS)
				.listRowSeparator(.hidden)
			#endif

			.task(id: phase == .active ? id : nil) {
				guard phase == .active, let id else { return }
				let image = try? await library.covers.image(id, client: library.client, kind: .fanart)
				if !Task.isCancelled { artwork = image }
			}
		}
		#if os(iOS)
			.listSectionMargins(.horizontal, 0)
		#endif
	}
}

struct ActivityFilters<Value: Equatable, Fields: View>: View {
	@Binding var value: Value
	let baseline: Value
	@ViewBuilder let fields: (Binding<Value>) -> Fields
	@State private var presented = false
	@State private var draft: Value?
	var body: some View {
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
					}.controlSize(.large).padding().sonarrBar()
				}
			}
			#if os(iOS)
				.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
			#endif
		}
	}
}

struct SortDirection: View {
	@Binding var ascending: Bool
	var body: some View {
		Picker("Direction", selection: $ascending) {
			Text("Ascending").tag(true)
			Text("Descending").tag(false)
		}.pickerStyle(.segmented)
	}
}
