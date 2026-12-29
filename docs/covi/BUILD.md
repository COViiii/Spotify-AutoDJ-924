# Covi Spotify · 30.10 beta build notes

The 30.10 beta includes the R27 Watch companion. The public IPA is unsigned and contains no personal provisioning profiles.

This fork targets Spotify 9.2.4 (920402656). The starting point for the mod is [Vitrine Beta 30](https://github.com/My-Name-Is-Jeff/vitrine/releases/tag/v1.0.0-beta.30) with Covi’s R27 changes. Upstream lists 9.2.4 as likely compatible. Covi 30.1 removes the subscription check from its own AutoDJ feature. It leaves the account type unchanged. The iPhone, Watch and extension binaries in the release come from the existing R27 package. The release replaces the mod, display names and primary iPhone icons and uses a new bundle ID. It leaves the original signer’s provisioning out.

## Build the mod

On an Apple silicon Mac, use full Xcode with an iOS 26 or newer SDK, Theos, GNU make and Python 3. Use a compatible local IPA that you have permission to use. The generated flag list is specific to that build.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export THEOS="$HOME/theos"
python3 scripts/extract-flags.py "/path/to/Spotify-9.2.4.ipa"
env -u MAKELEVEL gmake -C tweak -j6 all SG_DRIVER=0
```

The result is `tweak/.theos/obj/spotifyglass.dylib`. This builds the mod only. The included general-purpose packaging scripts cannot recreate the exact R27 Watch components from a different base. The diagnostic driver, optional download plugin and inspector are outside this release.

## Check the download

Download the IPA and `SHA256SUMS` from the [same release](https://github.com/COViiii/Spotify-AutoDJ-924/releases/tag/v1.0.0-beta.30.10). In that folder, run `shasum -a 256 -c SHA256SUMS` before you sign. Signing changes the checksum.

The public bundle ID is `io.github.coviiii.spotify`. Keep the Watch companion ID equal to the signed phone app ID. The Watch bundle ends in `.watchkitapp` and has its own `.intents` and `.widget` extensions. The phone has `.intents` and `.liveactivity`. If your signer strips nested apps, the Watch companion will be missing.

## Verification

| Area | Result for this beta |
| --- | --- |
| Queue in 30.10 | All 4 checks without Spotify’s button and all 57 with it passed in the simulator harness. On a signed-in Free account, opening the queue on CHIHIRO showed five upcoming tracks. Closing it restored the cover. The [screen recording](Covi-30.10-Player.mp4) also shows the planned transition to i love you. |
| Navigation in 30.9 | In the simulator, the tabs reopened on a short return at the bottom of Search and on Home. A separate gesture test passed four direction checks without lifting the finger. [Watch the simulator clip](Covi-30.9-scroll.mp4). |
| Device module | arm64 release build completed with the diagnostic driver off. |
| Account eligibility | Synthetic sign-in, disabled mixing, unsupported build, sign-out and a second session passed. This test exercises the session and initial play checks without Spotify credentials. |
| AutoDJ | 8,249 planner and streaming assertions passed in the test suite. All 22 manual style choices passed the fixture check. DSP tests covered 44.1 and 48 kHz. |
| Club | 186 queue checks, 420 runtime checks and 70 scoring checks passed per tested configuration. Archived device replays were unavailable. |
| Player on Free | A signed-in 30.5 simulator played Drugovi Budale to the end. Spotify supplied Alkohola Litar. This transition used ordinary playback. Both screenshots and the silent lyrics clip use the running app. |
| Player on Premium | The 30.4 diagnostic build reported two overlapping audio sources on an iPhone. This confirms mixing on that pair. It does not identify the effect. The 30.10 build omits remote diagnostics. |
| Empty queue | 109 checks passed on both macOS and iOS. In a separate simulator dry run, a simulated empty queue triggered a live Spotify Autoplay request. It returned HTTP 200 and one eligible recommendation was selected. The actual queue retained all 16 rows. No live append was tested. |
| End of track | On Free, 30.5 held the old cover for 10–11 seconds after two songs ended. In the 30.6 simulator, the player released the old cover after 0.17 s for Nije svejedno → Marakana, 0.15 s for [Marakana → Sledeca](Covi-Handoff-30.6.mp4) and 0.15 s for Sledeca → Da Se Nađemo Na Pola Puta. Each time measures when the app allowed the new artwork to appear. None of these three transitions confirmed overlapping audio. |
| Controls and artwork | Both simulator sizes passed 42 checks with three controls and 42 with five. Each passed 23 mix and artwork checks, including a delayed image, skipping, pausing, the white glow and transitions between local MP4 clips. The clip tests script the playback timeline. |
| Queue | Both sizes passed 56 music queue checks, 19 podcast checks, 10 sign-in checks and 25 Autoplay controls checks. |
| Settings | The earlier 30.1 menu demo was captured with a test shortcut. The 30.5 simulator screenshots use a signed-in account. Neither the shortcut nor the dry-run adapter is part of the release build. |
| Signed-out playback | With mixing enabled, three individual track links led to Spotify’s sign-in prompt. No track started and no Auto mix badge appeared. This is separate from testing a signed-in Free account. |
| Package | Reopened the IPA and checked 12 unsigned binaries in six bundles. The original Watch executables matched after removing their signatures. No personal provisioning profiles are included. |
| Open checks | The older SDK compatibility pass compiled 737 files. The stricter nullability check still fails on R27 code that may pass missing values into non-null parameters. The development driver also depends on private diagnostics headers. |
| Needs a device | A live 30.10 AutoDJ handoff with artwork on both account types, an actual empty queue on Premium, AirPlay and Watch pairing after re-signing. |

Run the focused checks from the repository root.

```sh
sh scripts/check.sh sources
cc -std=c11 -Wall -Werror scripts/tests/covi-mix-handoff.c -o /tmp/covi-mix-handoff
/tmp/covi-mix-handoff
sh harness/automix/account-session.sh
sh harness/automix/session-reset.sh
AUTOPLAY_SIMULATOR_UDID="YOUR_BOOTED_SIMULATOR_UDID" sh harness/autoplay/run.sh
sh harness/player/build.sh
sh harness/automix/live-accent.sh
python3 harness/automix/multi-style-edits.py
AUTOMIX_SIMULATOR_UDID="YOUR_BOOTED_SIMULATOR_UDID" sh harness/automix/club-simulator.sh
```

If a mix drops out after editing the queue, please include the two tracks, the edit, the audio route and whether playing a new playlist brought mixing back. Leave account details, device identifiers and signing files out of reports.
