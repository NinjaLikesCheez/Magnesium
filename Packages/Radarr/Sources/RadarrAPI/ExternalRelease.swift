import CryptoKit
import Foundation

public struct ReleasePreview: Decodable, Sendable, CustomStringConvertible {
	private struct Parsed: Decodable, Sendable {
		let quality: ReleaseResult.QualityModel?
	}
	fileprivate let title: String
	private let parsedMovieInfo: Parsed?
	public let movie: MovieSummary?
	public var parsed: Bool { parsedMovieInfo != nil }
	public var quality: String? {
		guard let value = parsedMovieInfo?.quality?.quality, (value.id ?? 0) > 0,
			let name = value.name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
		return name
	}
	public var description: String { "ReleasePreview(redacted)" }
}

public struct ExternalRelease: Encodable, Sendable, CustomStringConvertible {
	public enum Kind: String, Encodable, Sendable { case torrent, usenet }
	public enum Decision: Sendable { case approved, delayed, rejected }
	public struct Identity: Hashable, Sendable, CustomStringConvertible {
		fileprivate let digest: SHA256.Digest
		public var description: String { "ExternalRelease.Identity(redacted)" }
	}

	fileprivate let title: String
	fileprivate let downloadUrl, magnetUrl: String?
	fileprivate let `protocol`: Kind
	private let publishDate: String
	public let identity: Identity
	public var description: String { "ExternalRelease(redacted)" }
	private enum CodingKeys: String, CodingKey { case title, downloadUrl, magnetUrl, `protocol`, publishDate }

	public static func validTitle(_ title: String) -> Bool {
		!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !title.contains("://")
			&& !title.localizedCaseInsensitiveContains("magnet:") && title.rangeOfCharacter(from: .controlCharacters) == nil
	}

	public init?(title: String, link: String, kind: Kind, published: Date) {
		guard Self.validTitle(title), published.timeIntervalSince1970.isFinite,
			(1...9999).contains(Calendar(identifier: .gregorian).component(.year, from: published)),
			var parts = URLComponents(string: link, encodingInvalidCharacters: false),
			let scheme = parts.scheme?.lowercased(), parts.fragment == nil, parts.user == nil, parts.password == nil
		else { return nil }
		let key: Data
		if scheme == "magnet" {
			guard kind == .torrent, parts.host == nil, parts.path.isEmpty,
				let topics = parts.queryItems?.filter({ $0.name.lowercased() == "xt" }), topics.count == 1,
				let topic = topics.first?.value?.lowercased(), topic.hasPrefix("urn:btih:") else { return nil }
			guard let hash = Self.infoHash(topic.dropFirst("urn:btih:".count)) else { return nil }
			key = Data("urn:btih:".utf8) + hash
			magnetUrl = link
			downloadUrl = nil
		} else {
			guard scheme == "http" || scheme == "https", let host = parts.host, !host.isEmpty,
				host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil, (1...65535).contains(parts.port ?? 80),
				parts.url != nil else { return nil }
			parts.scheme = scheme
			parts.host = host.lowercased()
			if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
			if parts.path.isEmpty { parts.path = "/" }
			guard let normalized = parts.string else { return nil }
			key = Data(normalized.utf8)
			downloadUrl = link
			magnetUrl = nil
		}
		identity = Identity(digest: SHA256.hash(data: key))
		self.title = title
		self.protocol = kind
		publishDate = published.ISO8601Format()
	}

	// Both encodings carry exactly 160 bits, most significant bit first, without padding.
	private static func infoHash(_ text: Substring) -> Data? {
		let alphabet: [UInt8]
		let width: Int
		switch text.utf8.count {
		case 40:
			alphabet = Array("0123456789abcdef".utf8)
			width = 4
		case 32:
			alphabet = Array("abcdefghijklmnopqrstuvwxyz234567".utf8)
			width = 5
		default: return nil
		}
		var bytes = Data(capacity: 20)
		var buffer: UInt16 = 0
		var bits = 0
		for symbol in text.utf8 {
			guard let digit = alphabet.firstIndex(of: symbol) else { return nil }
			buffer = (buffer << width) | UInt16(digit)
			bits += width
			if bits >= 8 {
				bits -= 8
				bytes.append(UInt8(truncatingIfNeeded: buffer >> bits))
			}
		}
		return bytes
	}
}

extension RadarrClient {
	public func parseRelease(_ title: String) async throws -> ReleasePreview {
		guard ExternalRelease.validTitle(title) else { throw RadarrError.validation }
		let result: ReleasePreview = try await get("parse", query: [URLQueryItem(name: "title", value: title)])
		guard result.title == title else { throw RadarrError.invalidResponse }
		return result
	}

	private struct PushReply: Decodable, Sendable {
		let title, `protocol`: String
		let downloadUrl, magnetUrl: String?
		let mappedMovieId: Int?
		let approved, rejected, temporarilyRejected: Bool
		let rejections: [String]?
	}

	// ReleasePushController runs RSS decisions. It does not honor movieId or shouldOverride.
	public func push(_ release: ExternalRelease, expectedMovieID: Int) async throws -> ExternalRelease.Decision {
		guard expectedMovieID > 0, Int32(exactly: expectedMovieID) != nil else { throw RadarrError.validation }
		let replies: [PushReply] = try await post("release/push", body: release, expectedStatus: 200)
		guard replies.count == 1, let reply = replies.first, reply.title == release.title,
			reply.protocol == release.protocol.rawValue, reply.downloadUrl == release.downloadUrl,
			reply.magnetUrl == release.magnetUrl else { throw RadarrWriteError.uncertain }
		if reply.rejected && !reply.approved && !reply.temporarilyRejected {
			if let mapped = reply.mappedMovieId, mapped != expectedMovieID { throw RadarrWriteError.uncertain }
			return .rejected
		}
		guard reply.mappedMovieId == expectedMovieID else { throw RadarrWriteError.uncertain }
		if reply.temporarilyRejected && !reply.approved && !reply.rejected { return .delayed }
		guard reply.approved, !reply.rejected, !reply.temporarilyRejected, reply.rejections?.isEmpty != false
		else { throw RadarrWriteError.uncertain }
		return .approved
	}
}
