import CommonUI
import Deluge
import Observation
import SwiftNavigation
import SwiftUI

struct ServerBasicAuthentication {
	var enabled = false
	var username: String = ""
	var password: String = ""

	init(username: String? = nil, password: String? = nil) {
		enabled = username != nil && password != nil
		self.username = username ?? ""
		self.password = password ?? ""
	}

	func toAPIClient() -> BasicAuthentication? {
		guard enabled, !username.isEmpty && !password.isEmpty else {
			return nil
		}

		return .init(username: username, password: password)
	}
}

extension BasicAuthentication {
	func toServerBasicAuthentication() -> ServerBasicAuthentication {
		ServerBasicAuthentication(username: username, password: password)
	}
}
