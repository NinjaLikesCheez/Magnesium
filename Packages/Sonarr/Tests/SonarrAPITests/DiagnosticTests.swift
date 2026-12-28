import SonarrAPI
import Testing

@Test func separateDiagnosticScopes() {
	#expect(Diagnostic.updates.clear.name == "DeleteUpdateLogFiles")
	#expect(Diagnostic.application.clear.name == "DeleteLogFiles")
	for line in ["API-key: test", "https://example.invalid", "/private/folder", "Bearer value", "password=value"] {
		#expect(Diagnostic.safe(line) == "[redacted]")
	}
}
