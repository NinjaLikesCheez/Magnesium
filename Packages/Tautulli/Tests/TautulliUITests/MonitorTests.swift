import Foundation
import TautulliAPI
import Testing

@testable import TautulliUI

@MainActor @Suite struct MonitorTests {
	@Test func privacyDedupAndRevocation() throws {
		let monitor = ForegroundMonitor()
		let now = Date()
		monitor.record(.demo, at: now)
		#expect(monitor.events.isEmpty)
		monitor.enabled = true
		monitor.record(.demo, at: now)
		monitor.record(.demo, at: now)
		#expect(monitor.events.count == 2)
		monitor.record(nil, at: now)
		monitor.record(nil, at: now)
		#expect(monitor.events.first?.kind == .offline)
		#expect(monitor.events.count == 3)
		monitor.enabled = false
		#expect(monitor.events.isEmpty)
		monitor.enabled = true
		monitor.quiet = true
		monitor.record(.demo, at: now, hour: 23)
		#expect(monitor.events.isEmpty)
	}

	@Test func expirationAndRemoval() throws {
		let monitor = ForegroundMonitor()
		let now = Date()
		monitor.record(.demo, at: now)
		monitor.pin(try #require(Activity.demo.sessions.first))
		#expect(monitor.pinned != nil)
		#expect(monitor.count(at: now) == 4)
		#expect(monitor.count(at: now.addingTimeInterval(61)) == nil)
		let idle = try JSONDecoder().decode(Activity.self, from: Data(#"{"sessions":[]}"#.utf8))
		monitor.record(idle, at: now)
		#expect(monitor.pinned == nil)
		#expect(monitor.count(at: now) == 0)
		monitor.clearSnapshot()
		#expect(monitor.count(at: now) == nil)
	}
}
