//
//  StandardTorrentFile.swift
//  Magnesium
//
//  Created by ninji on 10/04/2025.
//
import Common
import Foundation

public struct StandardTorrentFile: Equatable, Hashable, Identifiable {
	public var id: Int { index }

	public var index: Int
	public var name: String
	public var path: String
	public var size: Int64
	public var progress: Float
	public var priority: StandardTorrentPriority

	public init(
		index: Int, name: String, size: Int64, progress: Float, priority: StandardTorrentPriority, path: String? = nil
	) {
		self.path = path ?? name
		self.index = index
		self.name = name
		self.size = size
		self.progress = progress
		self.priority = priority
	}
}

extension StandardTorrentFile {
	public func fullPath(in folder: String) -> String {
		let separator = folder.contains("\\") && !folder.contains("/") ? "\\" : "/"
		let relative = separator == "\\" ? path.replacingOccurrences(of: "/", with: separator) : path
		return folder + (folder.hasSuffix(separator) || folder.isEmpty ? "" : separator) + relative
	}

	public var localizedProgress: String {
		let size = self.size.formatted(Formatters.bytes)
		let progress = self.progress.formatted(Formatters.percentage)

		return "\(size) (\(progress))"
	}
}
