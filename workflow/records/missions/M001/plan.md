Strictly sequential, one commit per task, each independently verifiable.

## Task order
1. P1 — chore(platform)!: remove iOS, macOS, Windows and Linux projects, CI and tooling
2. P2 — chore(android)!: build arm64-v8a only
3. P3 — refactor(android)!: remove Android TV, Leanback and D-pad support
4. R1 — feat(discord)!: remove Discord integration
5. R2 — feat(accounts)!: remove Last.fm, ListenBrainz and Libre.fm scrobbling
6. R3 — feat(metadata)!: remove the cover resolution selector
7. R4 — feat(player)!: remove Open in External Player button and mode
8. R5 — feat(lyrics)!: remove AI lyrics and transcript translation
9. R9 — feat(l10n)!: keep English, Arabic and French and offer every kept language
10. R10 — chore(l10n)!: remove Crowdin and the About translators section
11. R11 — feat(analysis)!: remove the Hi-Res Authenticity check
12. R12 — feat(transcripts)!: remove on-device Whisper transcription
13. R6 — feat(convert)!: remove Convert Format
14. R7 — feat(recognition)!: remove Music Recognition
15. R8 — feat(app)!: remove Mornye remote services and links, move update checks to Sistrum
16. P4 — refactor(desktop)!: remove desktop branches from home, search and library
17. P5 — refactor(desktop)!: remove desktop branches from player, lyrics and queue
18. P6 — refactor(desktop)!: remove desktop branches from settings, onboarding and dialogs
19. P7 — refactor(desktop)!: delete the desktop UI
20. P8 — chore(desktop)!: remove desktop services and dependencies
21. P9 — refactor(platform)!: remove iOS branches from Dart
22. L1 — refactor(link)!: decouple retained features from Mornye on Other Devices
23. L2 — feat(link)!: remove Mornye on Other Devices and the DLNA server
24. N1 — feat(network)!: remove Network Storage UI and consumers
25. N2 — feat(network)!: remove network storage services and SMB support
26. B1 — refactor(backend): move local library, tags, cover and lyrics code into a neutral local crate
27. B2 — refactor(backend): neutral local backend owner and FFmpeg/SAF helpers
28. B3 — refactor(backend): neutral Dart backend provider
29. E1 — feat(metadata)!: remove Re-enrich, metadata autofill and Embedded Cover Size
30. E2 — feat(artwork)!: remove remote artist, album and animated artwork fetching
31. E3 — feat(home)!: remove weekly releases and online recommendations
32. E4 — feat(search)!: remove Explore and streaming previews
33. E5 — feat(search)!: remove online search, collections, online pages and concerts
34. E6 — feat(library)!: remove the wishlist, redownload, gap fill, CSV import and open elsewhere
35. E7 — feat(sharing)!: remove extension links, auth and cross-extension sharing
36. D2 — feat(downloads)!: remove music download UI, actions, settings screens and widget
37. D3 — refactor(downloads)!: delete the download engine and the history database
38. X1 — feat(extensions)!: remove store, extension settings and onboarding step
39. X2 — feat(lyrics)!: remove extension lyrics providers
40. X3 — refactor(extensions)!: delete the extension runtime and QuickJS
41. I1 — feat(icon)!: remove App Icon customization, keep the brand launcher icon
42. M1 — feat(theme)!: make Mornye the only theme
43. M2 — refactor(theme)!: remove Material Home and Now Playing layouts
44. M3 — refactor(theme)!: remove the Material settings shell and appearance page
45. M4 — refactor(theme)!: remove Material shell, navigation and transitions
46. M5 — refactor(theme)!: remove Material 3 Expressive, Material Symbols and remaining Material branches
47. Z1 — refactor(data)!: remove legacy migrations and old-format compatibility

Then the mandatory closing phases: Findings Cleanup ("Fix All Review Findings and Non-blockers"), Dead Code Cleanup ("Dead-code Sweep and Documentation Audit") and Final Integration (the final verification).

## Dependency notes
Platform projects, ABI and TV first; standalone features next; desktop branches in four area slices, then services and packages; Link is decoupled before deletion; local backend code is extracted before extension removal; music download producers are retired before the engine and history.db are deleted together; theme removal follows feature removal so fewer files are touched; legacy migrations go last.

## Traceability
| Removal ID | Tasks |
|---|---|
| R-PLAT-01/02/03/04 platform projects | P1 |
| R-PLAT-05 desktop services and dependencies | P8 |
| R-PLAT-06 desktop UI branches | P4, P5, P6, P7 |
| R-PLAT-07 iOS Dart branches | P9 |
| R-PLAT-08 Android TV | P3 |
| R-PLAT-09/11 ABI and native libraries | P2, final |
| R-PLAT-10/12 Rust targets and transitive natives | P1, P2, X3 |
| R-PLAT-13/14/15 CI, scripts, documents | P1, P2 and the documentation gate of every ticket |
| R-PLAT-16 platform tests | test_removals of P1, P3-P9 |
| R-MAT-01/02/03/08/13 | M1 |
| R-MAT-09/10 | M2 |
| R-MAT-07 | M3 |
| R-MAT-06/11 | M4 |
| R-MAT-04/05/12/14 | M5 |
| R-ICON-01..07 | I1 |
| R-EXT-01 provider and startup | B3, X3 |
| R-EXT-02/03 store, settings, onboarding | X1 |
| R-EXT-04 links, auth, sharing | E7 |
| R-EXT-05 search, explore, collections | E4, E5 |
| R-EXT-06 weekly releases, recommendations | E3 |
| R-EXT-07 downloads | B2, D2, D3 |
| R-EXT-08 history.db as library source | D2, D3 |
| R-EXT-09 redownload, gap fill, CSV, open elsewhere | E6 |
| R-EXT-10 re-enrich and autofill | E1 |
| R-EXT-11 remote artwork | E2 |
| R-EXT-12 extension lyrics | X2 |
| R-EXT-13 embedded cover size | E1 |
| R-EXT-14 runtime, crate, QuickJS | B1, X3 |
| R-STD-01 Discord | R1 |
| R-STD-02 scrobbling | R2 |
| R-STD-03 AI translation | R5 |
| R-STD-04 external player | R4 |
| R-STD-05 Convert Format | R6, D3 |
| R-STD-06 cover resolution | R3 |
| R-STD-07 Mornye on Other Devices | L1, L2 |
| R-STD-08 Network Storage | N1, N2 |
| R-STD-09 Cast sender (kept) | L1 |
| R-STD-10 DLNA server | L2 |
| R-STD-11 Music Recognition | R7 |
| R-STD-12 Hi-Res Authenticity check | R11 |
| R-STD-13 on-device Whisper transcription | R12 |
| R-L10N-01 app languages limited to English, Arabic and French | R9 |
| R-L10N-02 Crowdin and translators section | R10 |
| R-UP-01/02 upstream Mornye remote services and links; update check moved | R8 |
| R-CLEAN-01 legacy migrations and old formats | Z1 |
| Dead code left by all of the above | mandatory Dead Code Cleanup phase |

## Retained-feature regression matrix
| Retained feature | At-risk tasks | Verification |
|---|---|---|
| Local playback, queue, background service, notification, lock screen, audio focus, media session | R4, P8, L1, L2, B2, D2, I1 | music_player_* and playback_* tests; Android JVM tests; device: background playback suite and lock screen |
| Library scan, browse, search, counts (files and SAF) | N1, B1, B2, D3, Z1 | library_* tests; Rust scan tests; device: scan a SAF folder |
| Playlists, artists, albums, favorites, M3U | E5, L2, D3, Z1 | library_collections_* and m3u tests; device: open artist, album and playlist from local data |
| Manual metadata edit, manual artwork, CUE, ReplayGain, reorganize files | R3, R6, E1, B1, B2, D2 | tag writer tests; Rust tag tests; device: edit tags and cover on a SAF file, split CUE, reorganize |
| Local and embedded lyrics, built-in online lyrics, manual translation editor, romanization | R5, B1, E5, X2 | player_lyrics_* tests; Rust lyrics tests |
| English, Arabic and French UI, language selection, English fallback | R9 | localization tests; device: Arabic right-to-left pass |
| Audio Quality Analysis, Hi-Res output, duplicate cleanup verification | R11 | analysis and duplicate_audio_verification tests; Rust tests |
| Ready podcast and audiobook transcripts | R12 | spoken_transcript and player_media_kinds tests |
| Animated artwork renderer (cover.mp4) and embedded/local art | E2, L2, M2 | artwork tests; device visual check |
| Audio engine: EQ, gapless, crossfade, normalization, AutoMix | P2, P8 | equalizer and music_player tests; automix and replaygain integration suites |
| Podcasts, Audiobooks, Radio | L1, N1, N2, E5, E7, D2 | podcast_*, audiobook_*, radio_* tests; device smoke of each |
| Cast sender | L1, L2 | cast tests; Cast picker integration suite; device discovery |
| Device transfer / copy to USB | R6 | device transfer tests; device copy |
| Backup and restore, settings, onboarding | R2, D3, X1, M1, Z1 | backup_* and settings tests; fresh-install pass |
| Wishlist removal | E6 | collections and backup tests; device: no wishlist entry, Loved and playlists work |
| Local text search and mornye://search | E5, E7 | library_search tests; device: cold and warm search intent |
| Podcast feed intake (paste, share text/plain, OPML) | E5, E7 | podcast_provider and share_intent tests; device: share a feed URL |
| Opening audio files (VIEW/SEND) and play from search | R4, E7, I1 | Android JVM intent tests; device: open a file from a file manager |
| Mornye look, Liquid Glass 1.32.1, app shortcuts, deep links, sharing | I1, M1-M5, E7, R7 | mornye_* tests; device visual pass; merged manifest inspection |

## Baseline (before any change, commit 3fc23d69ae4b, Flutter 3.50.3)
PASS: pub get --enforce-lockfile, gen_l10n, dart format (3239 files), flutter analyze, cargo fmt, cargo clippy -D warnings, Android debug build with 340 JVM tests, arm64 and armv7 release APKs with check_backend_apk.py.
FAIL, pre-existing and recorded separately: flutter test 26332 passed, 68 skipped, 51 failed (on 3.50.3 it must be run in explicit batches, about 82 minutes); cargo test 1214 passed, 1 failed (mornye-link a_replayed_or_late_finish_fails); Flutter SDK check fails on 3.50.3 (needs 3.50.4); build_android.sh --lite stops at the same version gate.
NOT RUN: device, integration and instrumentation tests.

## Verification strategy
Toolchain: the same Flutter 3.50.4 SDK for Dart, Flutter and Gradle (android/local.properties), semantics patch applied and checked; the existing 3.50.3 SDK is left untouched.
Every task: recorded CHANGELOG SHA-256 and staged plus unstaged whitespace check, pub get, gen_l10n, format, analyze, targeted Flutter tests; Rust fmt/clippy/test when Rust is touched; Android build and JVM tests when native code, manifest, Gradle or packaging is touched; P2 and R1 also build and audit a release APK.
Until L2 removes the Link crate, cargo test runs as a required check that skips only the baseline failure a_replayed_or_late_finish_fails.
Final Integration: every Flutter test file is run in batches of 100 with a JSON report. A missing file, timeout, crash, load error, unfinished test, or a failure or skip not identical (file, name, error signature) to the pinned-SDK baseline fails the check. On the one approved arm64 phone: a release APK is installed on fresh data, started and uninstalled; instrumentation tests run; surviving device suites run in five shards against the same kind of baseline; the two profile aggregates run under flutter drive. Excluded suites and their reasons are listed in the check source. These are required checks: an unavailable phone blocks closure until resolved. Release-build evidence is reported separately from debug and profile runs.

## Documentation
Documentation sync is a hard gate of every task, in the same commit.