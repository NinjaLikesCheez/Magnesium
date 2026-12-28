import Combine
import Foundation
import os

/// A keychain implementation that uses the system keychain.
public final class SystemKeychain: Keychain {
	private let changeSubject = PassthroughSubject<KeychainChange, Never>()

	public var changePublisher: AnyPublisher<KeychainChange, Never> {
		changeSubject.eraseToAnyPublisher()
	}

	/// Creates a keychain used to access the system keychain.
	public init() {}

	public func data(for query: KeychainQuery) throws(KeychainError) -> Data? {
		let rawQuery = query.rawQuery(with: [
			kSecMatchLimit as String: kSecMatchLimitOne,
			kSecReturnData as String: true,
		])
		return try get(query: rawQuery)
	}

	public func set(_ data: Data, for query: KeychainQuery) throws(KeychainError) {
		let attributes = [kSecValueData as String: data]
		let status = SecItemUpdate(query.rawQuery() as CFDictionary, attributes as CFDictionary)
		if status == errSecItemNotFound {
			try add(query: query.rawQuery(with: attributes))
		} else if status != errSecSuccess {
			throw .system(status)
		}
		changeSubject.send(.updated(query, data))
	}

	public func removeData(for query: KeychainQuery) throws(KeychainError) {
		try delete(query: query.rawQuery())
		changeSubject.send(.deleted(query))
	}

	private func get(query: [String: Any]) throws(KeychainError) -> Data? {
		var result: AnyObject?

		let status = withUnsafeMutablePointer(to: &result) {
			SecItemCopyMatching(query as CFDictionary, $0)
		}

		guard status != errSecItemNotFound else {
			return nil
		}

		if status != errSecSuccess {
			os_log("%@: Failed to copy keychain item (%d)", #function, status)
			let error = KeychainError.system(status)
			ErrorReporting.capture(error, feature: .keychain, operation: .get)
			throw error
		}

		guard let data = result as? Data else {
			os_log("%@: Failed to cast result to data (%d)", #function, status)
			let error = KeychainError.unknown
			ErrorReporting.capture(error, feature: .keychain, operation: .get)
			throw error
		}

		return data
	}

	private func add(query: [String: Any]) throws(KeychainError) {
		let status = SecItemAdd(query as CFDictionary, nil)
		guard status == errSecSuccess else {
			os_log("%@: Failed to add keychain item (%d)", #function, status)
			let error = KeychainError.system(status)
			ErrorReporting.capture(error, feature: .keychain, operation: .add)
			throw error
		}
	}

	private func delete(query: [String: Any]) throws(KeychainError) {
		let status = SecItemDelete(query as CFDictionary)
		guard status == errSecSuccess || status == errSecItemNotFound else {
			os_log("%@: Failed to delete keychain item (%d)", #function, status)
			let error = KeychainError.system(status)
			ErrorReporting.capture(error, feature: .keychain, operation: .delete)
			throw error
		}
	}
}
