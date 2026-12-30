import CommonArrUI
import CommonUI
import RadarrAPI
import SwiftUI

struct MovieLookup: View {
	@Environment(\.scenePhase) private var phase
	@Environment(\.dynamicTypeSize) private var size
	@State private var model: Model
	private let covers: MovieCovers
	private let name: String
	private let detail: Movies.Detail

	init(session: RadarrSession, name: String, covers: MovieCovers, detail: @escaping Movies.Detail) {
		self.name = name
		_model = State(initialValue: Model(session: session))
		self.covers = covers
		self.detail = detail
	}

	var body: some View {
		let token = phase == .active ? model.request : nil
		List {
			Picker("Search by", selection: $model.scope) {
				Text("Title").tag(MovieLookupQuery.Scope.title)
				Text("TMDB ID").tag(MovieLookupQuery.Scope.tmdb)
				Text("IMDb ID").tag(MovieLookupQuery.Scope.imdb)
			}
			#if os(iOS)
				.pickerStyle(.menu)
			#endif
			#if !os(iOS)
				if let problem = model.problem { errorCard(problem) }
			#endif
			if model.failed {
				Button(model.selection == nil ? "Retry Search" : "Retry Library Check", action: model.retry)
			}
			if let movies = model.results {
				if movies.isEmpty {
					ContentUnavailableView("No matching movies", systemImage: "film")
				}
				ForEach(movies) { movie in
					Button { model.select(movie) } label: { row(movie) }
						.buttonStyle(.plain)
				}
			} else if model.request != nil {
				LoadingRows("Finding movies", layout: .poster, count: 4)
			} else if !model.failed {
				ContentUnavailableView("Find a Movie", systemImage: "magnifyingglass", description: guidance)
			}
		}
		.navigationTitle("Find a Movie")
		.searchable(text: $model.text, prompt: "Title or ID")
		.task(id: token) { await model.run(token) }
		.navigationDestination(item: $model.destination) { destination in
			switch destination {
			case .detail(let id): detail(id, covers)
			case .preview(let movie):
				MovieLookupPreview(movie: movie, session: model.session, name: name) { id in
					if model.destination == .preview(movie) { model.destination = .detail(id) }
				}.id(movie.tmdbId)
			}
		}
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
	}

	private var guidance: Text {
		switch model.scope {
		case .title: Text("Search Radarr by title, including movies outside your library.")
		case .tmdb: Text("Enter a positive TMDB number, such as 12345.")
		case .imdb: Text("Enter tt followed by seven or eight digits, such as tt1234567.")
		}
	}

	private func errorCard(_ problem: ConnectionForm.Model.Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") { model.retry() }
	}

	private func row(_ movie: LookupMovie) -> some View {
		let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
		return layout {
			Color.secondary.opacity(0.1).aspectRatio(2.0 / 3, contentMode: .fit).frame(width: 64).overlay {
				PublicArtwork(url: movie.poster, maxPixels: 400) { image in
					image.resizable().scaledToFit()
				} placeholder: {
					Image(systemName: "film").foregroundStyle(.secondary)
				}
			}.clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 4) {
				Text(movie.displayTitle).font(.headline)
				if let year = movie.displayYear { Text(year).font(.subheadline) }
				if let original = movie.distinctOriginal { Text(original).foregroundStyle(.secondary) }
				if model.selection == movie, model.request != nil { ProgressView("Checking library") }
			}
		}.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
			.accessibilityElement(children: .combine)
	}
}
