import Common
import Logging
import MagnesiumModule
import Sentry
import SentrySwiftUI
import SwiftUI

@main
struct MagnesiumApp: App {
	@State private var integrations = IntegrationStore.live()

	init() {
		SentrySDK.start { options in
			options.dsn = "https://83674bc4dc849f66d4a7101a558b20b4@o1151234.ingest.us.sentry.io/4511251402719232"

			options.sendDefaultPii = false
			options.attachScreenshot = false
			options.attachViewHierarchy = false
			options.enableLogs = false
			options.maxBreadcrumbs = 0
			// Service URLs, viewing searches and proxy headers must not enter automatic HTTP telemetry.
			options.enableNetworkTracking = false
			options.enableNetworkBreadcrumbs = false
			options.enableCaptureFailedRequests = false
			options.tracePropagationTargets = []
			#if DEBUG
				options.tracesSampleRate = 0
			#else
				options.tracesSampleRate = 0.05
			#endif

			#if os(iOS)
				// Let users report feedback by shaking the device.
				options.configureUserFeedback = { config in
					config.useShakeGesture = true
				}
			#endif
		}

		ErrorReporting.handler = { _, context in
			// Never forward raw SDK errors, filenames, URLs or server configuration.
			SentrySDK.capture(message: context.diagnosticName) { scope in
				scope.setTag(value: context.feature.rawValue, key: "feature")
				if let operation = context.operation {
					scope.setTag(value: operation.rawValue, key: "operation")
				}
			}
		}

		LoggingSystem.bootstrap { label in

			#if DEBUG
				var logger = StreamLogHandler.standardOutput(label: label)
				logger.logLevel = .debug
			#else
				let logger = StreamLogHandler.standardOutput(label: label)
			#endif
			return logger
		}
	}

	var body: some Scene {
		WindowGroup {
			AppView()
				.environment(integrations)
				.sentryTrace()
		}
	}
}
