import Foundation

/// Hold one immutable selection through review. No extraction or staging in app storage.
package struct BackupArchive: Sendable, CustomStringConvertible {
	package static let limit = 128 * 1024 * 1024
	package let data: Data
	package var description: String { "Backup archive (redacted)" }

	package init(_ data: Data) throws {
		guard data.count <= Self.limit else { throw RadarrError.validation }
		let zip = Directory(data: data)
		guard zip.valid else { throw RadarrError.validation }
		self.data = data
	}

	/// Structural check only. Radarr is responsible for interpreting the contents.
	/// Accept single-disk ZIPs with flat Radarr members, not arbitrary archive paths or links.
	private struct Directory {
		let data: Data

		func number(_ offset: Int, bytes: Int = 2) -> Int {
			guard offset >= 0, offset + bytes <= data.count else { return -1 }
			return (0..<bytes).reversed().reduce(0) { ($0 << 8) | Int(data[data.startIndex + offset + $1]) }
		}

		func name(_ offset: Int, length: Int) -> String? {
			guard offset >= 0, (1...16).contains(length), offset + length <= data.count else { return nil }
			let start = data.startIndex + offset
			return String(data: data[start..<(start + length)], encoding: .ascii)
		}

		var valid: Bool {
			let end = data.count - 22
			let count = number(end + 10)
			let start = number(end + 16, bytes: 4)
			guard end > 0, number(end, bytes: 4) == 0x0605_4b50, number(end + 20) == 0,
				number(end + 4, bytes: 4) == 0, (1...3).contains(count), number(end + 8) == count,
				start + number(end + 12, bytes: 4) == end else { return false }
			var cursor = start
			var members = Set<String>()
			for _ in 0..<count {
				guard cursor + 46 <= end, number(cursor, bytes: 4) == 0x0201_4b50,
					let entry = name(cursor + 46, length: number(cursor + 28)),
					["info", "config.xml", "nzbdrone.db", "radarr.db"].contains(entry.lowercased()),
					members.insert(entry.lowercased()).inserted,
					validEntry(cursor, named: entry, before: start) else { return false }
				cursor += 46 + number(cursor + 28) + number(cursor + 30) + number(cursor + 32)
			}
			return cursor == end && !members.subtracting(["info"]).isEmpty
				&& !members.isSuperset(of: ["nzbdrone.db", "radarr.db"])
		}

		func validEntry(_ cursor: Int, named entry: String, before start: Int) -> Bool {
			let local = number(cursor + 42, bytes: 4)
			let size = number(cursor + 20, bytes: 4)
			let expanded = number(cursor + 24, bytes: 4)
			let method = number(cursor + 10)
			let flags = number(cursor + 8)
			guard size > 0, expanded > 0, method == 8 || (method == 0 && size == expanded),
				flags & 1 == 0, number(cursor + 34) == 0, number(cursor + 40) & 0xf000 != 0xa000,
				local + 30 <= start, number(local, bytes: 4) == 0x0403_4b50,
				number(local + 6) == flags, number(local + 8) == method,
				name(local + 30, length: number(local + 26)) == entry else { return false }
			return local + 30 + number(local + 26) + number(local + 28) + size <= start
		}
	}
}
