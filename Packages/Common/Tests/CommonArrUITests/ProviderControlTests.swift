import CommonArrUI
import Testing

@Test func deletingReplacementDoesNotClearStoredSecret() {
	var edit = ProviderSecret.unchanged
	#expect(edit.input.isEmpty)
	edit.input = "synthetic"
	#expect(edit != .unchanged)
	edit.input = ""
	#expect(edit == .unchanged)
	#expect(edit != .clear)
	#expect(String(reflecting: ProviderSecret.replace("synthetic")).contains("synthetic") == false)
}
