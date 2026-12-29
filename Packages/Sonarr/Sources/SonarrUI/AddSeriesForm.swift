import SonarrAPI
import SwiftUI

extension MonitorPreset {
	var label: String {
		switch self {
		case .all: "All Episodes"
		case .future: "Future Episodes"
		case .missing: "Missing Episodes"
		case .existing: "Existing Episodes"
		case .firstSeason: "First Season"
		case .lastSeason: "Latest Season"
		case .pilot: "Pilot"
		case .recent: "Recent Episodes"
		case .none: "None"
		case .monitorSpecials: "Monitor Specials"
		case .unmonitorSpecials: "Unmonitor Specials"
		}
	}
	var explanation: String {
		switch self {
		case .all: "Track all regular episodes, excluding specials."
		case .future: "Track unaired regular episodes and those without an air date."
		case .missing: "Track regular episodes without files, including future episodes."
		case .existing: "Track only regular episodes with files."
		case .firstSeason: "Track the first regular season."
		case .lastSeason: "Track the most recent season."
		case .pilot: "Track only the first episode of the first regular season."
		case .recent: "Track the past 90 days, future episodes and those without an air date."
		case .none: "Stop monitoring this series and its episodes. Files stay in place."
		case .monitorSpecials: "Track specials without changing regular episodes."
		case .unmonitorSpecials: "Stop tracking specials without changing regular episodes."
		}
	}
	static var regular: [Self] { allCases.filter { $0 != .monitorSpecials && $0 != .unmonitorSpecials } }
}

struct AddSeriesForm: View {
	let hit: LookupHit
	let library: Library
	let open: (Series) -> Void
	@State private var options = AddPreferences()
	@State private var type = "standard"
	@State private var roots: [RootFolder] = []
	@State private var profiles: [Named] = []
	@State private var tags: [Named] = []
	@State private var loaded = false
	@State private var saving = false

	@State private var initial = true
	@State private var errorText: String?
	@State private var reload = UUID()

	static func preferenceKey(_ id: UUID) -> String { "Sonarr.add.\(id)" }
	private var key: String { Self.preferenceKey(library.installation) }
	private var root: RootFolder? { roots.first { $0.id == options.rootID } }
	private var request: AddRequest? {
		guard let root, root.accessible != false, let profile = options.profileID,
			profiles.contains(where: { $0.id == profile })
		else { return nil }
		return AddRequest(hit: hit, options: options, type: type, root: root.path)
	}
	var body: some View {
		Form {
			Section {
				AddSeriesHeader(show: hit.record)
					.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
					#if !os(tvOS)
						.listRowSeparator(.hidden)
					#endif

			}
			#if os(iOS)
				.listSectionMargins(.horizontal, 0)
			#endif
			if let errorText {
				Section {
					Text(errorText); Button("Reload Server Options") { reload = UUID() }.disabled(saving)
				}
			}
			if loaded {
				NavigationLink("Manage Root Folders") {
					RootFoldersView(client: library.client).onDisappear { reload = UUID() }
				}.disabled(saving)
				if roots.isEmpty || profiles.isEmpty {
					Text("Configure a root folder and a quality profile in Sonarr before adding a series.")
					Button("Reload Server Options") { reload = UUID() }.disabled(saving)
				} else {
					location.disabled(saving)
					monitoring.disabled(saving)
					Section {
						Toggle("Search for Missing Episodes", isOn: $options.missing)
						Toggle("Search for Upgrades Below Cutoff", isOn: $options.upgrades)
					} header: {
						Text("Search on Add")
					} footer: {
						Text("Enabled searches can start downloads immediately.")
					}.disabled(saving)
					Section {
						Button(action: add) { Text("Add").frame(maxWidth: .infinity, minHeight: 44) }
							.buttonStyle(.borderedProminent).disabled(!canAdd).actionProgress(saving, "Adding series")
							.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
					}
				}
			} else if errorText == nil {
				ProgressView("Loading server options")
			}
		}
		.navigationTitle("Add Series")
		#if os(iOS)
			.navigationBarTitleDisplayMode(.inline)
			.contentMargins(.top, 0, for: .scrollContent)
			.ignoresSafeArea(.container, edges: .top)
			.toolbar {
				ToolbarItem(placement: .topBarTrailing) {
					Button("Add", action: add).buttonStyle(.borderedProminent).disabled(!canAdd).actionProgress(
						saving, "Adding series")
				}
			}
		#endif
		.interactiveDismissDisabled(saving)
		.navigationBarBackButtonHidden(saving)
		.task(id: reload) { await load() }
	}
	private var canAdd: Bool { loaded && !saving && request != nil }
	private func add() {
		guard canAdd, let request else { return }
		saving = true
		Task { await submit(request) }
	}
	private var location: some View {
		Section {
			Picker("Root Folder", selection: $options.rootID) {
				ForEach(roots) { item in Text(item.path).tag(Optional(item.id)) }
			}
			if let bytes = root?.freeSpace { LabeledContent("Free space", value: bytes, format: .byteCount(style: .file)) }
			if root?.accessible == false { Text("This folder is unavailable. Choose another root folder.") }
			Picker("Quality Profile", selection: $options.profileID) {
				ForEach(profiles.compactMap(\.id), id: \.self) { id in
					Text(profiles.first { $0.id == id }?.name ?? "#\(id)").tag(Optional(id))
				}
			}
			Picker("Series Type", selection: $type) {
				ForEach(["standard", "daily", "anime"], id: \.self) { Text($0.capitalized).tag($0) }
			}
			Toggle("Season Folders", isOn: $options.seasonFolder)
			TagPicker(tags: tags, selection: $options.tags, source: library.client)
		} footer: {
			if let request { Text(request.suggestedPath) }
		}
	}
	private var monitoring: some View {
		Section {
			Picker("Monitor", selection: $options.monitor) {
				ForEach(MonitorPreset.regular, id: \.self) { Text($0.label).tag($0) }
			}
			Toggle("Monitor New Seasons", isOn: $options.monitorNew)
		} footer: {
			Text(options.monitor.explanation)
		}
	}
	private func load() async {
		errorText = nil
		do {
			async let paths = library.client.roots()
			async let qualities = library.client.profiles()
			async let labels = library.client.tags()
			let values = try await (paths, qualities, labels)
			try Task.checkCancellation()
			(roots, profiles, tags) = values
			if initial {
				options =
					UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(AddPreferences.self, from: $0) }
					?? AddPreferences()
				type = hit.record.seriesType ?? "standard"
				initial = false
			}
			if root == nil { options.rootID = roots.first { $0.accessible != false }?.id ?? roots.first?.id }
			if !profiles.contains(where: { $0.id == options.profileID }) { options.profileID = profiles.first?.id }
			options.tags.formIntersection(tags.compactMap(\.id))
			loaded = true
		} catch { if !Task.isCancelled { errorText = Problem(error).subtitle } }
	}
	private func submit(_ request: AddRequest) async {
		defer { saving = false }
		do {
			let show = try await library.client.add(request)
			UserDefaults.standard.set(try? JSONEncoder().encode(request.options), forKey: key)
			library.reconcile(show)
			open(show)
		} catch Failure.validation(let fields) {
			let profile = fields.contains { $0.propertyName.lowercased().contains("profile") }
			errorText =
				profile
				? "Quality profile unavailable. Reload the server options." : "Check the folder, profile and series settings."
		} catch {
			errorText = "Could not confirm the add. Retrying checks Sonarr first."
		}
	}
}
