import SonarrAPI
import SwiftUI

struct QualitySizes: View {
	let client: Client
	let jobs: Jobs
	let server: String
	@State private var catalog: QualityCatalog?
	@State private var rows: [QualityRange] = []
	@State private var error: String?
	@State private var busy = false
	@State private var reset = false
	@State private var save = false
	private var changes: [QualityRange] { rows.filter { catalog?.rows.contains($0) == false } }
	var body: some View {
		Form {
			if let error { Text(error) }
			if busy { ProgressView() }
			if let catalog {
				Section {
					Text("Sizes are MB per minute. A blank minimum uses the server minimum. Blank upper limits mean unlimited.")
					Text("Range: \(catalog.bounds.min.formatted()) to \(catalog.bounds.max.formatted()) MB/min")
				}
				ForEach($rows) { $row in
					SonarrDisclosure("\(row.weight) · \(row.title)") {
						TextField("Quality name", text: $row.title)
						number("Minimum", $row.minSize)
						number("Preferred", $row.preferredSize)
						number("Maximum", $row.maxSize)
						if !row.valid(catalog.bounds) {
							Text("Check the name and order: minimum ≤ preferred ≤ maximum.").foregroundStyle(.red)
						} else {
							ForEach([30, 60], id: \.self) { minutes in
								let size = row.estimate(minutes: minutes)
								LabeledContent("\(minutes) min preferred", value: size.map { $0.formatted() + " MB" } ?? "Unlimited")
							}
						}
					}
				}
				Button("Save Changes (\(changes.count))") { save = true }
					.disabled(changes.isEmpty || !changes.allSatisfy { $0.valid(catalog.bounds) }).buttonStyle(.borderedProminent)
				Button("Reset All Sizes", role: .destructive) { reset = true }.disabled(!changes.isEmpty)
			} else {
				Button("Retry") { Task { await load() } }
			}
		}
		.navigationTitle("Quality Sizes")
		.disabled(busy || jobs.busy(.resetSizes))
		.task { if catalog == nil { await load() } }
		.task(id: jobs.busy(.resetSizes)) {
			guard jobs.busy(.resetSizes) else { return }
			while !Task.isCancelled && jobs.busy(.resetSizes) {
				await jobs.refresh()
				if jobs.busy(.resetSizes) { try? await Task.sleep(for: .seconds(3)) }
			}
		}
		.onChange(of: jobs.busy(.resetSizes)) { _, running in if !running { Task { await load() } } }
		.safeAreaInset(edge: .bottom) { JobBanner(jobs: jobs) }
		.confirmationDialog("Save on \(server)?", isPresented: $save, titleVisibility: .visible) {
			Button("Save") { Task { await submit() } }
		} message: {
			Text(changes.map(\.title).joined(separator: ", "))
		}
		.confirmationDialog("Reset all sizes on \(server)?", isPresented: $reset, titleVisibility: .visible) {
			Button("Reset Sizes", role: .destructive) {
				Task {
					await jobs.submit(.resetSizes); await load()
				}
			}
		} message: {
			Text("Reset limits, keeping titles: " + rows.map(\.title).joined(separator: ", "))
		}
	}
	private func number(_ label: String, _ amount: Binding<Double?>) -> some View {
		HStack {
			Text(label)
			TextField("Default", value: amount, format: .number.precision(.fractionLength(0...10)))
				.multilineTextAlignment(.trailing).accessibilityLabel(label)
			Button("Clear") { amount.wrappedValue = nil }.buttonStyle(.plain)
		}
	}
	private func load() async {
		guard !busy else { return }
		busy = true
		defer { busy = false }
		do { let result = try await client.qualityCatalog(); catalog = result; rows = result.rows; error = nil } catch {
			self.error = "Unable to refresh quality sizes."; catalog = nil
		}
	}
	private func submit() async {
		guard let catalog, !busy, !changes.isEmpty else { return }
		let submitted = changes
		busy = true
		var confirmed = true
		do { try await client.saveQuality(submitted, from: catalog) } catch { confirmed = false }
		busy = false
		await load()
		if !confirmed || !submitted.allSatisfy({ rows.contains($0) }) {
			error = "Save not verified. Check current server values."
		}
	}
}
