# Navigation UI regression

Run `python3 ios/Tools/NavigationUITests/run.py` from the repository root with full Xcode and the dedicated iOS 27.3 simulator `Jarvis-AppChecks72` shut down. Create it once if needed with `xcrun simctl create Jarvis-AppChecks72 com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-3`. The runner refuses to use a different or already active simulator. It runs one destination with parallel testing disabled and shuts that simulator down at the end.

The runner copies the current app, extension, Core sources, and unmodified project generator into a temporary directory. It adds a standard `com.apple.product-type.bundle.ui-testing` target and an XCTest scheme only to that copy. It calls `xcodebuild test` and exports the XCTest result summary, case hierarchy, screenshots and attachment manifest via `xcresulttool`. The temporary project and DerivedData are removed after each run. The production app and project remain unchanged.

Each test launches the application with local demo data. Chinese and English run separately.

- **Memory** starts on Home, taps the native Memory tab, opens Projects and checks the category header and back button. It taps the selected native tab again and checks that both the Projects and People cards return, the category back button disappears and the map entry is absent. As a separate assertion, switching to Home and back must preserve the selected category.
- **People** checks that the map is absent from the overview, opens People, taps the map, checks all five friend nodes, selects a node, switches to the searchable list and back, verifies the two family members, dismisses the sheet and returns to all memories. A separate English test opens the frequency explanation.
- **Home** starts with an existing demo conversation, verifies the transcript, taps the button identified by `home.newChat` and checks the localized landing title, local demo note, absence of the old message, and active Jarvis tab.

- **Repeated dark navigation** runs four consecutive rounds from Home to Memory, Work, Settings and Home. Every tap must leave the app in the foreground, select the expected native tab and expose the correct page-specific control. The last dark Home screen is attached.

Each timestamped directory in `results/` contains the Xcode log, input hashes, device shutdown receipt, original `.xcresult`, test summaries and exported attachments. Test-authored PNG attachments have `zh-` or `en-` prefixes in the manifest. The app receives no live pairing, authentication or network arguments. A failed build is recorded separately from test assertion failures.

Run `python3 ios/Tools/NavigationUITests/verify.py ios/Tools/NavigationUITests/results/<timestamp>` to verify the run and index full-resolution screenshots. The complete suite expects seven tests, 39 taps and 23 screenshots. Use `--legacy-four` or `--legacy-five` only to inspect historical receipts. Use `--people-only` only for the result from running just `testPeopleDark` and `testPeopleLight` through XCTest.
