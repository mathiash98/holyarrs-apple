# Apple TV discovery checks

These optional XCTest cases drive an installed, signed-in HolyArrs app with the Siri Remote. Use an idle test device with permission. They use live library data. Run one case at a time, starting on the matching screen.

1. Generate the separate test project in this directory with `xcodegen generate`. Open Discovery.xcodeproj, set the signing team and select the paired TV. Change the bundle ID in DiscoveryTests.swift if the installed app uses a different one.
2. In HolyArrs, set up the starting screen below. Run just that method in the Xcode test navigator.
3. Review the screenshots in the test report. They may contain private viewing history.

| Method | Starting screen | Check |
|---|---|---|
| testLibraryEntry | Library tab focused, with at least two playable cards in the first row | Down reaches media, Right updates the artwork and synopsis, Up returns to Library. Compare both screenshots. |
| testSearchReturn | Search with the empty keyboard focused and enough Dune results for two rows | The grid mixes movies and shows. Opening a second-row poster and pressing Back restores that poster. |
| testQueuedMenu | Open the menu of a queued, manageable qBittorrent item | Force start is focused, with Pause and Move to top of queue available. This test never selects an action. |

For actor pagination, open a person with at least two pages of credits. Verify descending release years, select More movies and compare the focused card with the first new credit returned by the server. Press Back from its details and verify that the card remains focused.
