import AppIntents
import TautulliUI

struct PlaybackShortcuts: AppIntentsPackage {
	static var includedPackages: [any AppIntentsPackage.Type] { [TautulliShortcuts.self] }
}
