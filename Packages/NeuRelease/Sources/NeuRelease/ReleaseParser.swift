import CNeuRelease
import Foundation

/// Reuse one parser for successive names. Each instance owns a single native parser
/// and must stay on one isolation domain.
public final class ReleaseParser {
	public struct Release: Equatable, Sendable {
		public let title: String?
		public let year: Int?
		public let season: Int?
		public let episode: Int?
		public let resolution: String?
		public let source: String?
		public let isDegraded: Bool
	}

	public enum ParseError: Error {
		case modelUnavailable
		case invalidName
		case parsingFailed
	}

	private let parser: OpaquePointer

	public init() throws {
		var handle: OpaquePointer?
		guard let model = Bundle.module.url(forResource: "model", withExtension: nil, subdirectory: "Resources"),
			rp_parser_new(model.path(percentEncoded: false), &handle) == RP_OK, let handle
		else { throw ParseError.modelUnavailable }
		parser = handle
	}

	deinit {
		rp_parser_free(parser)
	}

	public func parse(_ name: String) throws -> Release {
		// The C API accepts a null-terminated UTF-8 string.
		guard !name.isEmpty, !name.utf8.contains(0) else { throw ParseError.invalidName }
		var result: OpaquePointer?
		guard rp_parse(parser, name, &result) == RP_OK, let result else { throw ParseError.parsingFailed }
		defer { rp_result_free(result) }

		var view = rp_result_view()
		guard rp_view(result, &view) == RP_OK else { throw ParseError.parsingFailed }

		// The stated bits in rp_result_view distinguish S00 and E00 from missing fields.
		return Release(
			title: view.title.map(String.init(cString:)),
			year: view.stated & 1 != 0 ? Int(view.year) : nil,
			season: view.stated & 2 != 0 ? Int(view.season) : nil,
			episode: view.stated & 8 != 0 ? Int(view.episode) : nil,
			resolution: rp_str(result, RP_FIELD_SCREEN_SIZE).map(String.init(cString:)),
			source: rp_str(result, RP_FIELD_SOURCE).map(String.init(cString:)),
			isDegraded: view.degraded != 0
		)
	}
}
