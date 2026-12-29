# Sonarr verification

Run `xcrun swift test` in Packages/Sonarr. The journey uses a new actor per installation, synthetic keys and injected transports. No real network, indexer or download client is involved. Both servers issue series ID 4. Search remains queued until the test advances it. The negative assertions deliberately try a second grab, the wrong server key, an unknown episode and a premature search. To check the tripwire locally, replace the duplicate grab's expected error with an ordinary throwing call. The test must fail. Revert that edit before pushing.

Run the Magnesium scheme's Magnesium test plan on an iOS simulator. Check the journey alongside restorePreviewAndRemoveOnlySelectedRecord (preview migration, relaunch and scoped removal) and interruptedReplacementKeepsWorkingRecord (failed credential replacement). CI also builds SonarrUI for macOS, visionOS and tvOS. tvOS presents expanded details and uses buttons rather than swipe actions. Export a calendar on a platform with a file picker.

## Simulator walkthrough

Use two disposable test installations with synthetic media, not production credentials or download clients. The unit test transport is not installed in the app.

1. Restore a preview installation, configure it and add a second server with overlapping IDs. Add a series without automatic searches. Relaunch and verify the selected server, title, artwork and preferences.
2. With a large seeded library and Network Link Conditioner enabled, scroll rapidly, filter and switch servers during refresh. Confirm late rows and covers never enter the other server. Disable conditioning after testing.
3. Enable VoiceOver and the largest accessibility text size. Verify focus order and spoken monitoring state. Toggle monitoring without a swipe, run an episode search and inspect Jobs. Verify queued, running and terminal states. Compare release rejection reasons in dark appearance without relying on color.
4. Use a fixture download. Fail a grab, verify no automatic replay, then select a different release. Open Queue, preview the download, keep a rejected file unselected and confirm only the matched path. Check episode file details after completion.
5. Interrupt a connection edit and relaunch. Check that the old connection still works. Remove one test installation and verify the other remains accessible. Restore simulator appearance and accessibility settings.
