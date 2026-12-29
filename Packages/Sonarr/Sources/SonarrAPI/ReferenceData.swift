import Foundation

extension Client {
	public func languages() async throws -> [Named] { try await decode(.getLanguage()) }
	public func indexers() async throws -> [Named] { try await decode(.getIndexer()) }
	public func indexerFlags() async throws -> [Named] { try await decode(.getIndexerFlag()) }
	public func downloadClients() async throws -> [DestinationClient] { try await decode(.getDownloadClient()) }
	public func qualityOptions() async throws -> [QualityOption] { try await decode(.getQualityDefinition()) }
	public func allExclusions() async throws -> [Exclusion] { try await decode(.getImportListExclusion()) }

	// The file editor needs the original resources for lossless edits.
	public func languageRows() async throws -> [Wire] { try await decode(.getLanguage()) }
	public func qualityRows() async throws -> [Wire] { try await decode(.getQualityDefinition()) }
	public func updateRows() async throws -> [Wire] { try await decode(.getUpdate()) }
	public func logFiles(updates: Bool) async throws -> [Wire] {
		try await decode(updates ? .getLogFileUpdate() : .getLogFile())
	}
}
