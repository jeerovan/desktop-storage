# Desktop Storage implementation plan

Build a Flutter desktop app that lets a user start at a filesystem root, find a large folder, understand its contents, move selected items to the system trash, and see the updated totals. Browsing and cleanup must work with AI unconfigured or offline.

Active development targets are macOS, Debian and Windows x64. Platform results and outstanding verification are recorded below.

## Phase 1 — Establish the three desktop targets

| Task | Status | Depends on | Work and completion criteria |
| --- | --- | --- | --- |
| T01 · Launch the application | completed | None | Scaffold the three Flutter desktop runners. Check the SDK, host architecture, build tools, and access to a graphical session on the local Mac and designated Windows and Debian hosts. Use an interactive credential prompt when connecting to Windows. Complete when the normal app launcher opens a window on each target and the tested configurations are recorded here. [Flutter desktop guide](https://docs.flutter.dev/platform-integration/desktop) |
| T02 · Prove filesystem capabilities | in progress | T01 on the target OS | Test volume enumeration, mount and link detection, permission errors, free-space reads, and native trash using a disposable directory. Restore a trashed item through the desktop and verify its contents. Test an unavailable trash destination and verify the source survives. Document platform differences here before choosing dependencies. |

Keep navigation, selection, scan state, and AI presentation in Dart. Put platform-specific operations behind small adapters. Reuse plugins only where the capability checks establish the required behavior. Candidate trash APIs are Foundation on macOS, the Windows Shell recycle operation, and GIO on Debian. The critical selection criterion is whether an item can be skipped safely when recycling is unavailable. [Foundation](https://developer.apple.com/documentation/foundation/filemanager/trashitem%28at%3Aresultingitemurl%3A%29) · [Windows Shell](https://learn.microsoft.com/en-us/windows/win32/api/shobjidl_core/nf-shobjidl_core-ifileoperation-setoperationflags) · [GIO](https://docs.gtk.org/gio/method.File.trash.html)

## Phase 2 — Browse and measure storage

| Task | Status | Depends on | Work and completion criteria |
| --- | --- | --- | --- |
| T03 · Browse a volume | in progress | T01, T02 | Open the system drive root on Windows and `/` on macOS and Debian. List immediate entries first. Represent the root by Home alone. Use clickable folder names for the rest of the breadcrumb and request access when the user opens a locked folder. Open mounted volumes from the listing. A mounted volume or share requires an explicit choice. Verify the starting location, navigation, an unreadable folder, and switching volumes on each OS. |
| T04 · Calculate sizes progressively | in progress | T03 | Scan in the background with bounded concurrency. Stop obsolete work when the user switches folders or volumes. Aggregate logical bytes within the selected filesystem, skip link and junction targets, and fade in zero, one, two and three periods in the size column of every pending folder. Use three static periods for reduced motion. Reuse completed folder totals for the session, including measured subtrees of an interrupted scan. Skip known privacy boundaries during background enumeration and distinguish locked rows from partially measured ancestors. Expose skipped-entry reasons and show allocated size in details only when reliable. Verify known totals, an empty directory, a sparse file, an unreadable subtree, a link cycle, and a mount boundary. |
| T05 · Sort and select during a scan | in progress | T04 | Sort by logical size, largest first. Track selections and the scroll anchor by entry identity across updates. Support mouse and keyboard navigation and multi-selection of files and folders. On a large test tree, open another folder before scanning finishes, then return. Verify responsive navigation, accurate final ordering, stable focus and selection during updates, and that late results never populate the wrong folder. |

## Phase 3 — Deliver recoverable cleanup

| Task | Status | Depends on | Work and completion criteria |
| --- | --- | --- | --- |
| T06 · Protect targets and move selections to trash | in progress | T02, T05 | Show the trash action when items are selected. Define protected OS locations per platform and share the same eligibility check with AI hints. Recheck the selected entry’s identity, location, and eligibility immediately before the native operation. Skip replaced entries, roots, protected locations, and unsupported destinations. Verify an ordinary file and a folder can be restored, a link’s target survives, and a repeat click cannot submit the same batch twice. |
| T07 · Reconcile the result | in progress | T06 | Report how many items moved and why others failed. Keep surviving failed items visible and selected for retry. After each successful move, subtract known bytes from complete ancestor totals or invalidate uncertain totals. Reuse unaffected sibling measurements, discard older scan results, and read current volume free space. Verify a mixed-success batch, a retry, navigation back to the parent, and restart after interruption. The actual filesystem determines the new listing, and a restart never replays a trash request. |

## Phase 4 — Add optional directory explanations

| Task | Status | Depends on | Work and completion criteria |
| --- | --- | --- | --- |
| T08 · Configure the provider and consent flow | in progress | T03 | Ask AI opens the AI page when unconfigured. Support named model profiles, ring selection, editing, deletion and migration of the existing single-provider record. Use the OS credential store for saved keys. Return to the original folder after setup. Preview the destination and the exact directory metadata to be sent, then obtain consent. Include the current folder’s full path and immediate entries’ names, types, and sizes in directory requests. The separate storage analysis previews measured areas and a bounded set of eligible examples. For oversized listings, disclose the omitted count in the preview. Verify cancel, restart, later previews, and renewed consent on endpoint change using a recording test endpoint and synthetic names. |
| T09 · Explain the folder and annotate rows | in progress | T06, T08 | Ask the configured provider for a directory summary and optional per-entry hints with reasons and uncertainty. Treat filenames and responses as untrusted text. Match hints only to eligible entries in the request snapshot. Ignore unknown entries and responses for a folder or provider the user has left. Hints never change selection or invoke cleanup. Verify a valid response, ambiguous advice, a proposed protected target, malformed output, and timeout followed by retry. Verify one configured provider through the app using a disposable directory. |

## Phase 5 — Verify one release candidate

| Task | Status | Depends on | Work and completion criteria |
| --- | --- | --- | --- |
| T10 · Run the complete desktop journey | in progress | T01–T09 | Build from one identified source snapshot for all three targets. Launch each resulting artifact as a normal desktop user. Complete the journey below on macOS, Windows, and Debian. Record the artifact, OS, observed outcome, and any remaining gap for each target here. |

1. Start with AI unconfigured. Browse from the default root to a disposable test tree, drill into the largest folder, revisit a breadcrumb, open Home, and navigate to another mounted volume. Confirm partial sizes remain identifiable and navigation works during a scan.
2. Select known files and a folder, move them to trash, inspect the parent total, then restore a sample through the OS and verify its contents. Repeat with an unavailable trash destination and confirm the original survives. Use disposable items for all cleanup tests.
3. Open Ask AI, configure a test provider, inspect the preview, and cancel. Verify the endpoint received no directory data. Repeat with consent, inspect the explanation and hints, and confirm selection stayed under user control. Change endpoints and verify consent is required again.
4. Restart the app. Confirm saved provider settings load, listing sizes reflect the current filesystem, and no scan result, hint, or cleanup action from the prior session appears in the new one.

During implementation, run scanner and policy tests against controlled filesystem trees, widget tests for navigation and consent, and native integration checks on each target. A simulated error can verify the UI while real desktop checks establish trash behavior, permissions, and launcher wiring. If a host lacks a graphical session or a required filesystem fixture, record the specific unverified criterion. Complete T10 only after checking the three candidate runs against the acceptance criteria in this plan and applying the repository’s verification gate when available.

## Initial implementation and verification

All three desktop runners use the shared Flutter browser, a cancellable native size worker and platform-specific recoverable cleanup and credential storage. The task statuses cover the original three-platform plan.

| Target | Development workspace and release launch |
| --- | --- |
| macOS | Use Flutter at `/Volumes/JS/Apps/flutter-3.50.2/bin/flutter`. Build with `flutter build macos --release` using that SDK, then open `build/macos/Build/Products/Release/Desktop Storage.app`. Xcode 27.2 requires a deployment target of macOS 12 or newer. This direct-distribution build runs with ordinary user filesystem permissions. macOS privacy controls still apply. |
| Debian 12.15 x86_64 | Work in `/home/pi/developement/desktop-storage` with `/home/pi/developement/flutter-3.50.2/bin/flutter`. Build with `flutter build linux --release` using that SDK. Launch `build/linux/x64/release/bundle/desktop_storage` in the graphical session. The native helper uses GTK/GIO and libsecret. |
| Windows | Build with Flutter 3.50.2 and Dart 3.14.2. The dependency lockfile was verified on Windows. Run `build/windows/x64/runner/Release/desktop_storage.exe` with its bundled files. The helper uses Win32 file identities, Windows Shell recycling, and user-scoped DPAPI for named profiles. |

| Tasks | Verified on the initial macOS and Debian implementation |
| --- | --- |
| T01–T02 | Release builds produced visible windows owned by the expected executables. The packaged native helper on each host passed six checks, including permission-denied trash with source preservation and byte-checked recovery. |
| T03–T05 | Desktop integration builds started at the root, navigated into a disposable home folder, displayed known logical bytes, and returned to the parent. Native tests measured a sparse file, reported an unreadable subtree as partial, and skipped a link cycle. A separate read-only Mac disk image and Debian tmpfs fixture remained outside their parent totals. The Flutter suite checked reordering with selection and navigating away while a scan was outstanding. A separate 201-row widget fixture kept the same file selected and its scroll position within one logical pixel when a folder moved to the top. |
| T06–T07 | A desktop integration build on each OS moved a selected file to trash, refreshed its parent to zero, and restored its original bytes. Native tests also restored a folder and a link, preserved the link target, and rejected a replaced file. A widget test retained a failed selection after a mixed batch and completed its retry. On both desktops, a runtime fixture terminated the process during an eight-file batch and started a fresh process. The remaining files retained their contents, selection was empty, no move was replayed, and all fixture files were recovered. |
| T08–T09 | Controlled provider tests checked that cancel sent no metadata, approval sent only the previewed metadata, and advice matched eligible entries. A transport regression covers a timed-out request, malformed output, and successful retry. The Mac desktop flow saved and reloaded a disposable test record in the login Keychain. Cancel followed by consent produced exactly one request at a recording endpoint, and the fixture record was removed. On Debian the same desktop flow saved settings in an isolated Secret Service session, reloaded them, cancelled one preview, then obtained and displayed a summary from a real local Ollama chat model. The app kept selection empty. The temporary server, model and test settings were removed. |
| T10 | The declared-evidence gate matched five cases covering release windows and instrumented cleanup on macOS and Debian plus the live Debian AI journey. Windows was outside this initial verification run. Release startup and the instrumented cleanup journey were checked separately. The source fingerprint matched across 37 application, native, test, dependency, and runner files on the two hosts. Seven Flutter tests and six native filesystem tests passed per host. |

Development uses Flutter 3.50.2 on both hosts. The template's macOS 10.15 deployment target and Flutter 3.41.9's universal-binary verification both failed with Xcode 27.2. The current Mac release builds with a 12.0 deployment target and both processor architectures. Execution was verified on Apple silicon. Earlier fixture failures were corrected and rerun, including the temporary-folder parent, process launch inside a widget test, and the HTTP override in a transport test.

A synthetic request to the Debian CPU-hosted model took 59 seconds with the initial prompt and exceeded the original 45-second deadline. The app now requests a short structured explanation, allows up to three minutes, and lets the user cancel. Leaving the directory cancels its request and discards late advice.

The initial two-host evidence covers local volumes, controlled mounts, and the desktop journeys above. A disconnected network-share retry remains unverified.

## Grayscale browser update

The shared UI uses Home and clickable breadcrumbs, compact rows, ring selection, muted folders for incomplete measurements, and long-press details. The footer keeps item count and “Measured Size” visible in bold. Directory measurements and volume availability use decimal units. The decimal display passed 27 Flutter tests and a macOS desktop test that measured a 201 MiB fixture as 210.8 MB and displayed Recent activity at the same decimal scale. A stale Xcode precompiled Flutter module was rebuilt before the desktop test passed. AI, Recent, and Guide are available in the three-dot menu.

macOS passed analysis, nine Flutter tests, and the instrumented desktop journey covering menu navigation, path navigation, details, selection, trash, parent totals, and file restoration. The release bundle opened a visible window. An early Home test read the previous frame; the final assertion waits for both the root breadcrumb and its listing. On Debian 12, the updated release opened on the active GNOME desktop. The Linux desktop test browsed from root, measured a disposable folder, moved its file to Trash, observed its parent size drop to zero and restored the contents through GIO.

## Folder access and size reuse

T03, T04 and T07 cover the session cache and folder-access behavior. macOS implementation and local verification are completed. On Debian, the updated browser journey and the packaged Linux helper passed their applicable checks.

On macOS, static analysis, 11 Flutter tests, eight packaged-helper checks and the instrumented desktop journey passed. The browser test confirmed that deleting a nested file updated two cached ancestors while preserving the sibling measurement. The desktop journey revisited an 11-byte folder, moved its file to Trash, observed zero in its parent and restored the original contents. The release opened a visible window. The native privacy check used a disposable home directory, and the UI checked cancel, denial and retry with a controlled filesystem. A fresh macOS system consent prompt remains unverified.

T04 queued-folder indicator is available for macOS review. Every pending folder reserves three period widths in the size column. Each period fades in over 200 ms, and all three fade out together at the end of the two-second cycle. Reduce Motion displays three steady periods. A measurement, error or cancellation removes the indicator. Analysis and all 27 Flutter tests passed, including checks for intermediate opacity, placement, stable names, queued folders, and reduced motion. The rebuilt macOS review window opened locally.

T08–T09 Gemini response handling was verified on macOS with synthetic directory metadata. Gemma returned HTTP 200 with a thought block before its fenced JSON answer. The parser skips that prefix and rejects a thought-only or unfinished answer. A second live request through the production client returned a summary and zero hints. Static analysis and 14 Flutter tests passed. This live test supplied provider settings directly.

T08–T09 named models and storage analysis are completed on macOS. Static analysis, 17 Flutter tests, nine packaged-helper checks and two desktop journeys passed. A disposable Keychain service and loopback provider verified persistence after browser reconstruction, first-use setup, selection for both AI actions, deletion, cancellation, exact-preview consent and local mapping of eligible hints. A component test covered migration of a legacy provider record. Reading the owner's existing Keychain entry triggered macOS authorization and was cancelled. Tests now use the actual bounded sample and wait for page transitions and tappable rows. The Debian desktop test passed with isolated Secret Service storage and a loopback provider, including model selection, startup reconstruction and consent for storage analysis.

T08 Ask AI folder context is verified on macOS. The consent preview includes the full current folder path. A loopback provider received the exact approved JSON with the path and immediate entry names. Cancellation, static analysis and all 26 Flutter tests passed.

T03–T04 access indicators are completed on macOS. A directly locked folder or gated mount displays a padlock. A readable folder with inaccessible descendants keeps its measured size and adds a padlock. The permission flag survives cached subtree reuse. Analysis, 27 Flutter tests, 11 packaged-helper tests and the macOS browsing journey passed. The desktop fixture verified both icons, normal parent navigation, and the parent changing from 3 B with a lock to 4 B after access. The test waits for the intended breadcrumb after navigating a reordered listing. A macOS system consent dialog was not exercised.

## Recent storage activity

T11 · Recent folder activity — completed on macOS for the revised cutoff. The Recent page uses a seven-day window and an inclusive 100 MiB threshold for recently modified files or net growth. Depends on T03 and T04. Analysis and 21 Flutter tests passed, including exact and one-byte-below cutoff cases for both activity measures. The macOS desktop test showed a 100 MiB dependency group, excluded a dormant 101 MiB folder and opened a 110 MiB growth result after rescanning.

T11 is also verified on Debian 12. The desktop Recent test observed both recent writes and measured growth, excluded the inactive folder and opened the selected source.

## AI configuration transfer

T12 · Import and export model profiles — completed on macOS. Depends on T08. Verification included analysis, 26 Flutter tests and a macOS desktop journey using native Save and Open panels and an isolated Keychain service. Two profiles, both synthetic keys and the selected model survived export, removal, import and reopening the page. Cancelling the preview preserved the empty store. Component tests covered missing keys, endpoint changes, malformed input, size limits and owner-only file permissions. The initial desktop test opened the menu before the root listing enabled AI. The verified test waits for the normal enabled menu. The updated release opened one visible instance. T12 is also verified on Debian. A native GTK Save dialog and two Open dialogs exercised export, cancelled import and confirmed import. Both synthetic keys and the selected model survived reopening the AI page.

## Debian release verification

T04 · The updated Debian release shows three dots fading in sequentially in the size column for queued folders. All 27 Flutter tests and 10 applicable packaged-helper tests passed. The release opened on the active desktop with the same AOT library as the archived bundle.

The Debian 12 x86_64 release was rebuilt from 38 hash-matched source, runner, dependency and test files. The release window was visible on the active GNOME desktop through X11, and one release instance remained after testing. Analysis passed along with 27 Flutter tests and 10 applicable packaged-helper tests. One native test is macOS-specific. Four instrumented desktop journeys passed in isolated displays. They exercised browsing and Trash recovery, Recent activity, named models with a loopback AI provider, and native configuration transfer. The declared-evidence check matched the release startup and the four instrumented journeys.

## macOS application bundle

T01 · Local macOS packaging — completed. The release is named “Desktop Storage” and includes a grayscale disk icon. The copy in `build/distribution/Desktop Storage.app` launched through macOS Launch Services with the expected window title. Bundle files and symlinks matched the release, the packaged 128 px icon matched the source, and the ad-hoc signature verified for both architectures. All 11 helper tests passed from the relocated bundle.

## Windows x64 release verification

T01 and the Windows paths for T03–T09 and T11 were exercised on Windows build 26300. The release opened in the signed-in desktop session. A separate instrumented run started at the system drive root, measured a nested fixture, opened Guide and AI, recycled a file, updated the parent total, and restored its contents through the Windows Shell. Recent identified writes and subsequent growth. Named profiles survived browser reconstruction, and the loopback provider received the approved folder path and storage snapshot.

The packaged helper measured a Unicode filename, skipped a junction, refused mismatched identities and locked files, restored a file and a directory, and round-tripped a disposable DPAPI record. An explicit ACL denial produced the direct and inherited lock indicators under the ordinary desktop token. The elevated SSH token had backup privileges and could read that same fixture. All 27 Flutter tests passed on Windows and macOS. This Windows host exposes one physical drive letter. A separate desktop test mapped a temporary drive to a disposable directory, opened it through the explicit access prompt, disconnected it, and recovered its contents with Refresh after reconnection. Home returned to the system drive. A second physical volume and disconnected SMB share remain unverified.

T12 passed on the Windows desktop with a fresh, isolated DPAPI store. The native Save dialog exported both model profiles, and two Open dialogs exercised preview cancellation and confirmed import. Keys and the selected profile survived reopening the AI page. A component check read the replaced export's Windows ACL and confirmed that only the current user had access.

The portable ZIP contains the complete release directory. All 15 extracted files matched the release byte-for-byte. The extracted app opened on the signed-in desktop and its helper passed the native checks. The Windows and Mac copies of the archive have the same SHA-256 digest.

The Windows declared-evidence check matched six cases for release startup, browsing and recovery, Recent activity, AI model selection, configuration transfer, and mapped-drive reconnection.

## Inactive folders

T13 · All and Inactive tabs — completed on macOS. Scan below the folder open in All, use the newest modification among all descendant entries without following links or crossing mounts, and omit empty, zero-byte and incomplete candidates. Use calendar-month cutoffs of 1, 3, 5 or 12. On macOS, 32 Flutter tests, 13 packaged-helper checks and the dedicated desktop journey passed. The journey verified real expansion, safe rejection after a recent change, system Trash and recovery. A loopback provider received the approved metadata. The broader desktop journey stopped at the existing Keychain profile read. The Debian 12 x86_64 desktop journey also passed for expansion, changed-folder rejection and system Trash recovery. The Windows x64 desktop journey passed for the same behaviors, including Recycle Bin recovery.

T14 · Protected folder selection — completed in the macOS debug preview. All and Inactive allow AI review of protected folders, show a crossed-out trash can beside their names, and limit Trash to eligible selections. All 33 Flutter tests passed. In the running macOS app, selecting /System kept Ask AI available and hid the Trash action. Mixed selections and AI payloads were checked with fixture storage and a test provider.

T15 · Preserve Inactive results after Trash — completed on macOS, Debian 12 x86_64 and Windows x64. A successful move updates the existing inventory, ancestor sizes and expanded rows. A regression test checks the scan scope and scroll offset. All 37 Flutter tests passed, and the macOS journey verified the expanded sibling through both a rejected move and a successful system Trash move and recovery.

The Debian release review passed static analysis, 37 Flutter tests and 12 Linux helper checks. The current AppImage and tarball both opened under Xvfb. Both Debian packages display the native window title `desktop_storage`.

The updated Windows x64 checkout passed static analysis and all 37 Flutter tests with Flutter 3.50.2. An extracted portable release opened on the signed-in desktop. All 14 extracted files matched the release. The packaged helper verified dates, access controls and Recycle Bin recovery. Setup compiled with the 10 DLLs in the selected x64 VC143 redistributable directory. Its wizard opened on the signed-in desktop and was dismissed before installation.
