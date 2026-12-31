import SwiftUI

/// Text entry alone never requests deletion of a saved credential.
public enum ProviderSecret: Equatable, Sendable, CustomStringConvertible {
	case unchanged, replace(String), clear

	public var description: String { "ProviderSecret(redacted)" }
	public var input: String {
		get { if case .replace(let value) = self { return value }; return "" }
		set { self = newValue.isEmpty ? .unchanged : .replace(newValue) }
	}
}

public struct ProviderSecretInput: View {
	private let title: String
	private let stored: Bool
	@Binding private var edit: ProviderSecret
	@State private var replacing = false

	public init(_ title: String, stored: Bool, edit: Binding<ProviderSecret>) {
		self.title = title
		self.stored = stored
		_edit = edit
	}

	public var body: some View {
		VStack(alignment: .leading) {
			if !stored || replacing || !edit.input.isEmpty {
				SecureField(title, text: $edit.input).privacySensitive()
			} else if edit == .clear {
				Text("\(title) will be empty")
			} else {
				Button("Replace \(title)") { replacing = true }
				Button("Clear \(title)", role: .destructive) { edit = .clear }
			}
			if stored && (replacing || edit != .unchanged) {
				Button("Keep saved \(title)") { edit = .unchanged; replacing = false }
			}
		}
		.buttonStyle(.borderless)
	}
}

public struct ProviderTextInput: View {
	private let title: String
	private let placeholder: String
	@Binding private var text: String

	public init(_ title: String, placeholder: String = "", text: Binding<String>) {
		self.title = title
		self.placeholder = placeholder
		_text = text
	}

	public var body: some View {
		VStack(alignment: .leading) {
			Text(title).font(.caption)
			TextField(placeholder, text: $text).accessibilityLabel(title).privacySensitive()
		}
		.autocorrectionDisabled()
		#if os(iOS) || os(visionOS)
			.textInputAutocapitalization(.never)
		#endif
	}
}

/// The adapter owns option identity, selection cardinality and wire values.
public struct ProviderChoices: View {
	private let title: String
	private let labels: [String]
	private let selected: Set<Int>
	private let choose: (Int) -> Void

	public init(_ title: String, labels: [String], selected: Set<Int>, choose: @escaping (Int) -> Void) {
		self.title = title
		self.labels = labels
		self.selected = selected
		self.choose = choose
	}

	public var body: some View {
		Menu(title) {
			ForEach(labels.indices, id: \.self) { index in
				Button { choose(index) } label: {
					Label(labels[index], systemImage: selected.contains(index) ? "checkmark.circle.fill" : "circle")
				}
			}
		}.disabled(labels.isEmpty)
		let names = labels.indices.filter(selected.contains).map { labels[$0] }
		if !names.isEmpty { Text(names.joined(separator: ", ")).font(.caption).privacySensitive() }
	}
}
