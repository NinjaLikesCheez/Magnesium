import CommonArrUI
import Testing

@Test func clearingThenKeepingSavedSecretDiscardsReplacement() {
	var edit = ProviderSecret.replace("synthetic")
	edit = .clear
	#expect(edit.input.isEmpty)
	#expect(edit == .clear)
	edit = .unchanged
	#expect(edit.input.isEmpty)
	edit.input = "another"
	#expect(edit == .replace("another"))
}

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
