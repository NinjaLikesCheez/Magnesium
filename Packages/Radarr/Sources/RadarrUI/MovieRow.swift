import RadarrAPI
import SwiftUI

struct MovieRow: View {
	let movie: MovieSummary
	let covers: MovieCovers
	let grid: Bool
	let locationUnverified: Bool
	@Environment(\.dynamicTypeSize) private var size

	var body: some View {
		let layout =
			grid || size.isAccessibilitySize
			? AnyLayout(VStackLayout(alignment: .leading, spacing: 9))
			: AnyLayout(HStackLayout(spacing: 14))
		layout {
			MoviePoster(movieID: movie.id, revision: movie.posterRevision, covers: covers)
				.frame(width: grid ? nil : 80)
			VStack(alignment: .leading, spacing: 4) {
				Text(movie.displayTitle).font(.headline).fixedSize(horizontal: false, vertical: true)
				Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
				if movie.monitored == nil { Text("Monitoring unknown") }
				if locationUnverified {
					Label("Location unverified", systemImage: "questionmark.circle")
				} else if let present = movie.filePresent {
					if present {
						Label("Listed by Radarr", systemImage: "doc")
						if let quality = movie.movieFile?.quality?.quality?.name, !quality.isEmpty { Text(quality) }
					} else {
						Label("Missing file", systemImage: "minus.circle")
					}
				}
				if !locationUnverified, let bytes = movie.fileSize {
					Text(bytes, format: .byteCount(style: .file)).foregroundStyle(.secondary)
				}
			}.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
		}
		.contentShape(Rectangle())
		.accessibilityElement(children: .combine)
	}

	private var subtitle: String {
		let availability = movie.isAvailable.map { $0 ? "Available" : "Not yet available" } ?? "Availability unknown"
		return [movie.releaseYear.map(String.init), movie.releaseStatus, availability]
			.compactMap { $0 }.joined(separator: " · ")
	}
}
