import Foundation

public enum Failure: Error, Equatable {
	case address, key, path, login, tls, offline, timeout, redirect, unsupported, invalidResponse
	case validation([FieldIssue]), server(Int)
}

public struct FieldIssue: Decodable, Sendable, Equatable {
	public let propertyName: String
	public let errorCode: String?
	public var errorMessage: String?
}

public struct Page<Record: Decodable & Sendable>: Decodable, Sendable {
	public let page, pageSize, totalRecords: Int
	public let records: [Record]
}

public struct Status: Decodable, Sendable {
	public let appName, version: String
	public let instanceName: String?
	public var preview: Bool { version.hasPrefix("5.") }
	public var supportsLibrary: Bool { version.hasPrefix("4.") || preview }
}

final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
	func urlSession(
		_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
		newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
	) {
		completionHandler(nil)
	}
}

public struct Client: Sendable {
	public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
	private let base: URL
	private let key: @Sendable () async throws -> String
	private let transport: Transport
	private static let session: URLSession = {
		let config = URLSessionConfiguration.ephemeral
		config.urlCache = nil
		config.httpCookieStorage = nil
		config.urlCredentialStorage = nil
		return URLSession(configuration: config)
	}()

	public init(
		address: String, key: @escaping @Sendable () async throws -> String,
		transport: Transport? = nil
	) throws {
		guard let url = URL(string: address, encodingInvalidCharacters: false),
			["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false,
			url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
		else { throw Failure.address }
		self.base = url
		self.key = key
		self.transport =
			transport ?? { request in
				let (data, response) = try await Self.session.data(for: request, delegate: RedirectBlocker())
				guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
				return (data, http)
			}
	}

	public func providerSettingsURL(_ kind: ProviderType) -> URL {
		let route = kind == .notification ? "connect" : kind == .metadata ? "metadata" : kind.rawValue + "s"
		return base.appending(path: "settings").appending(path: route)
	}
	public func ping() async throws {
		guard try await send(.getPing()).status == "OK" else { throw Failure.invalidResponse }
	}
	public func probe() async throws -> Status {
		let status: Status = try await decode(.getSystemStatus())
		guard status.appName.lowercased() == "sonarr", status.supportsLibrary else { throw Failure.unsupported }
		if status.preview {
			do {
				let _: [Series] = try await decode(.getSeries(tvdbId: Int(Int32.max)))
			} catch Failure.path { throw Failure.unsupported }
		}
		return status
	}
	public enum Compatibility: Sendable, Equatable { case stable, compatibilityOnly, previewReads }
	public func compatibility() async throws -> Compatibility {
		let current = try await probe()
		guard current.preview else { return .stable }
		do {
			let data = try await previewRead(.status, query: [])
			let other = try JSONDecoder().decode(Status.self, from: data)
			guard other.appName.lowercased() == "sonarr", other.version == current.version,
				other.instanceName == current.instanceName
			else { return .compatibilityOnly }
			return .previewReads
		} catch is CancellationError { throw CancellationError() } catch { return .compatibilityOnly }
	}
	enum PreviewRead: String { case status = "system/status", statistics }
	func previewRead(_ route: PreviewRead, query: Query) async throws -> Data {
		let url = try base.appending(path: "api/v5").appending(path: route.rawValue).withSonarrQuery(query)
		return try await perform(url, method: "GET", body: nil)
	}

	public func send<Response>(_ endpoint: SonarrEndpoint<Never, Response>) async throws -> Response {
		let value = try await endpoint.response(from: bytes(endpoint))
		try Task.checkCancellation()
		return value
	}

	public func send<Body, Response>(_ endpoint: SonarrEndpoint<Body, Response>, body: Body) async throws -> Response {
		let value = try await endpoint.response(from: bytes(endpoint, body: body))
		try Task.checkCancellation()
		return value
	}

	// Feature projections may require a stricter subset of fields than the optional OpenAPI resources.
	func decode<Response, Value: Decodable & Sendable>(
		_ endpoint: SonarrEndpoint<Never, Response>
	) async throws -> Value {
		let data = try await bytes(endpoint)
		guard let value = try? JSONDecoder().decode(Value.self, from: data) else { throw Failure.invalidResponse }
		try Task.checkCancellation()
		return value
	}

	func bytes<Response>(_ endpoint: SonarrEndpoint<Never, Response>) async throws -> Data {
		try await execute(endpoint, body: nil)
	}

	func bytes<Body, Response>(_ endpoint: SonarrEndpoint<Body, Response>, body: Body) async throws -> Data {
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .custom { date, encoder in
			var box = encoder.singleValueContainer()
			try box.encode(SonarrV3.timestamp(date))
		}
		return try await execute(endpoint, body: encoder.encode(body))
	}

	// Full-resource edits and polymorphic commands must retain fields absent from the schema.
	func bytes<Body: SonarrResource, Response>(
		_ endpoint: SonarrEndpoint<Body, Response>, preserving data: Data
	) async throws -> Data {
		try await execute(endpoint, body: data)
	}

	func saveResource<Resource: SonarrResource>(
		_ data: Data, id: Int?, create: SonarrEndpoint<Resource, Resource>,
		update: (Int) -> SonarrEndpoint<Resource, Resource>
	) async throws {
		_ = try await bytes(id.map(update) ?? create, preserving: data)
	}

	private func execute<Body, Response>(_ endpoint: SonarrEndpoint<Body, Response>, body: Data?) async throws -> Data {
		let url = try endpoint.url(relativeTo: base)
		switch endpoint.route {
		case .ping: return try await perform(url, method: endpoint.method.rawValue, body: body, authenticated: false)
		case .calendarFeed: return try await perform(url, method: endpoint.method.rawValue, body: body, calendarFeed: true)
		case .api, .v3: return try await perform(url, method: endpoint.method.rawValue, body: body)
		}
	}

	public func calendarFile(_ options: FeedOptions) async throws -> Data {
		try await send(
			.getCalendarFeed(
				pastDays: options.pastDays, futureDays: options.futureDays, tags: options.filter.tagList,
				unmonitored: options.filter.unmonitored, premieresOnly: options.filter.premieresOnly, asAllDay: options.allDay))
	}

	typealias Query = [URLQueryItem]

	private func perform(
		_ url: URL, method: String, body: Data?, authenticated: Bool = true, calendarFeed: Bool = false
	) async throws -> Data {
		try Task.checkCancellation()
		var request = URLRequest(url: url)
		request.httpMethod = method
		request.httpBody = body
		if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
		do {
			let secret = authenticated ? try await validatedKey() : nil
			request.setValue(secret, forHTTPHeaderField: "X-Api-Key")
			try Task.checkCancellation()
			let (data, response) = try await transport(request)
			try Task.checkCancellation()
			if method == "POST", response.statusCode == 400, body == nil, url.lastPathComponent == "testall" {
				let tests = try? JSONDecoder().decode([ProviderTest].self, from: data)
				if tests?.isEmpty == false { return data }
			}
			let payload = try Self.validate(data, response)
			if calendarFeed, let secret { try FeedOptions.validate(payload, excluding: secret) }
			return payload
		} catch {
			if Task.isCancelled || error is CancellationError { throw CancellationError() }
			if let failure = error as? Failure { throw failure }
			switch (error as? URLError)?.code {
			case .cancelled: throw CancellationError()
			case .timedOut: throw Failure.timeout
			case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
				.serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
				.clientCertificateRequired:
				throw Failure.tls
			default: throw Failure.offline
			}
		}
	}

	private static func validate(_ data: Data, _ response: HTTPURLResponse) throws -> Data {
		switch response.statusCode {
		case 200..<300:
			let prefix = String(bytes: data.prefix(128), encoding: .utf8) ?? ""
			let markup = prefix.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<")
			if response.mimeType == "text/html" || markup {
				throw Failure.login
			}
			return data
		case 300..<400: throw Failure.redirect
		case 401, 403: throw Failure.key
		case 404: throw Failure.path
		case 400:
			if let issues = try? JSONDecoder().decode([FieldIssue].self, from: data) { throw Failure.validation(issues) }
			fallthrough
		default: throw Failure.server(response.statusCode)
		}
	}
}

extension Client {
	private func validatedKey() async throws -> String {
		let secret = try await key()
		guard !secret.isEmpty, secret.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.key }
		return secret
	}

	func liveSocket() async throws -> URLSessionWebSocketTask {
		let secret = try await validatedKey()
		var parts = URLComponents(url: base.appending(path: "signalr/messages"), resolvingAgainstBaseURL: false)
		parts?.scheme = base.scheme?.lowercased() == "https" ? "wss" : "ws"
		guard let url = parts?.url else { throw Failure.address }
		var request = URLRequest(url: url, timeoutInterval: 30)
		request.setValue(secret, forHTTPHeaderField: "X-Api-Key")
		let socket = Self.session.webSocketTask(with: request)
		socket.delegate = RedirectBlocker()
		return socket
	}
}
extension Client {
	public func logPreview(_ name: String, updates: Bool) async throws -> String {
		guard name.hasSuffix(".txt"), !name.contains(".."),
			name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-.".contains($0)) })
		else { throw Failure.path }
		let path = updates ? "api/v3/log/file/update" : "api/v3/log/file"
		let request = try await authorizedFile(base.appending(path: path).appending(path: name))
		let (stream, response) = try await Self.session.bytes(for: request, delegate: RedirectBlocker())
		guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.invalidResponse }
		var data = Data()
		for try await byte in stream {
			if data.count >= 262144 { stream.task.cancel(); break }
			data.append(byte)
		}
		guard let end = data.lastIndex(of: 10), let text = String(data: data.prefix(end), encoding: .utf8) else {
			throw Failure.invalidResponse
		}
		return text.split(separator: "\n").map { Diagnostic.safe(String($0)) }.joined(separator: "\n")
	}
	private func authorizedFile(_ url: URL) async throws -> URLRequest {
		let secret = try await validatedKey()
		var request = URLRequest(url: url)
		request.setValue(secret, forHTTPHeaderField: "X-Api-Key")
		return request
	}
}
extension Client {
	public func backups() async throws -> [Wire] { try await decode(.getSystemBackup()) }
	public func checkedBackup(_ row: Wire) async throws -> Int {
		guard let id = row["id"].integer, try await backups().filter({ $0["id"].integer == id }) == [row] else {
			throw ConfigError.outdated
		}
		return id
	}
	public func deleteBackup(_ row: Wire) async throws {
		let id = try await checkedBackup(row)
		_ = try await send(.deleteSystemBackupById(id: id))
	}
	public static func backupPath(_ row: Wire) throws -> String {
		let path = row["path"].string
		let parts = path.components(separatedBy: "/")
		guard parts.count == 4, parts[0].isEmpty, parts[1] == "backup", parts[3] == row["name"].string,
			parts[3].lowercased().hasSuffix(".zip"), !path.contains(".."),
			path.allSatisfy({ $0.isLetter || $0.isNumber || "-._/ ".contains($0) })
		else { throw Failure.path }
		return String(path.dropFirst())
	}
	public func exportBackup(_ row: Wire) async throws -> URL {
		_ = try await checkedBackup(row)
		let request = try await authorizedFile(base.appending(path: Self.backupPath(row)))
		let (file, response) = try await Self.session.download(for: request, delegate: RedirectBlocker())
		let manager = FileManager.default
		defer { try? manager.removeItem(at: file) }
		let size = try manager.attributesOfItem(atPath: file.path)[.size] as? NSNumber
		guard (response as? HTTPURLResponse)?.statusCode == 200, size?.intValue == row["size"].integer else {
			throw Failure.invalidResponse
		}
		try Task.checkCancellation()
		let destination = manager.temporaryDirectory.appending(path: UUID().uuidString + ".zip")
		do {
			try manager.moveItem(at: file, to: destination)
			try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
			#if os(iOS) || os(visionOS)
				try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: destination.path)
			#endif
			try Task.checkCancellation()
			return destination
		} catch { try? manager.removeItem(at: destination); throw error }
	}
}
extension Client {
	public static func validateArchive(_ file: URL, size: Int) throws {
		guard file.isFileURL, ["zip", "db", "xml"].contains(file.pathExtension.lowercased()), size > 0, size <= 500_000_000
		else { throw Failure.invalidResponse }
	}
	public func restoreServer(_ row: Wire) async throws -> Bool {
		let id = try await checkedBackup(row)
		let data = try await send(.postSystemBackupRestoreById(id: id))
		return try JSONDecoder().decode(Wire.self, from: data)["restartRequired"].enabled
	}
	public func restoreUpload(_ file: URL) async throws -> Bool {
		let access = file.startAccessingSecurityScopedResource()
		defer { if access { file.stopAccessingSecurityScopedResource() } }
		let meta = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
		guard let size = meta.fileSize, meta.isRegularFile == true else { throw Failure.invalidResponse }
		try Self.validateArchive(file, size: size)
		let boundary = UUID().uuidString
		let manager = FileManager.default
		let temp = manager.temporaryDirectory.appending(path: UUID().uuidString)
		guard manager.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
			throw Failure.invalidResponse
		}
		defer { try? manager.removeItem(at: temp) }
		#if os(iOS) || os(visionOS)
			try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: temp.path)
		#endif
		let input = try FileHandle(forReadingFrom: file)
		defer { try? input.close() }
		let output = try FileHandle(forWritingTo: temp)
		defer { try? output.close() }
		let name = "restore." + file.pathExtension.lowercased()
		let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\n"
		try output.write(contentsOf: Data((header + "Content-Type: application/octet-stream\r\n\r\n").utf8))
		var count = 0
		while let data = try input.read(upToCount: 65536), !data.isEmpty {
			try Task.checkCancellation()
			count += data.count
			guard count <= size else { throw ConfigError.outdated }
			try output.write(contentsOf: data)
		}
		guard count == size else { throw ConfigError.outdated }
		try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
		try output.synchronize()
		var request = try await authorizedFile(base.appending(path: "api/v3/system/backup/restore/upload"))
		request.httpMethod = "POST"
		request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
		try Task.checkCancellation()
		let result = try await Self.session.upload(for: request, fromFile: temp, delegate: RedirectBlocker())
		guard (result.1 as? HTTPURLResponse)?.statusCode == 200 else { throw ConfigError.unconfirmed }
		return try JSONDecoder().decode(Wire.self, from: result.0)["restartRequired"].enabled
	}
}
