//
//  BasicAuthenticationSection.swift
//  Magnesium
//
//  Created by ninji on 11/04/2025.
//
import SwiftUI

struct BasicAuthenticationSection: View {
	@Binding var basicAuthentication: ServerBasicAuthentication

	var body: some View {
		Section {
			Toggle(isOn: $basicAuthentication.enabled) {
				Text("Enable Basic Authentication")
			}

			if basicAuthentication.enabled {
				TextField("Username", text: $basicAuthentication.username)
					.textContentType(.username)
					.autocorrectionDisabled()
					#if os(iOS)
						.autocapitalization(.none)
					#endif

				SecureField("Password", text: $basicAuthentication.password)
					.textContentType(.password)
					.autocorrectionDisabled()
					#if os(iOS)
						.autocapitalization(.none)
					#endif
			}
		} header: {
			Text("Basic Authentication Settings")
		} footer: {
			Text("This is an additional layer of authentication that may be provided by your server.")
		}
	}
}
