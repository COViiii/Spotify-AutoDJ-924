# Covi Spotify · Beta 30.2 preview build notes

The 30.2 preview omits Ultra. Links to the 30.1 IPA still refer to that earlier release.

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

Download the IPA and `SHA256SUMS` from the [same release](https://github.com/COViiii/Spotify-AutoDJ-924/releases/tag/v1.0.0-beta.30.1). In that folder, run `shasum -a 256 -c SHA256SUMS` before you sign. Signing changes the checksum.

The public bundle ID is `io.github.coviiii.spotify`. Keep the Watch companion ID equal to the signed phone app ID. The Watch bundle ends in `.watchkitapp` and has its own `.intents` and `.widget` extensions. The phone has `.intents` and `.liveactivity`. If your signer strips nested apps, the Watch companion will be missing.

## Verification

| Area | Result for this beta |
| --- | --- |
| Device module | arm64 release build completed with the diagnostic driver off. |
| Account eligibility | Synthetic sign-in, disabled mixing, unsupported build, sign-out and a second session passed. This test exercises the session and initial play checks without Spotify credentials. |
| AutoDJ | 8,249 planner and streaming assertions passed in the test suite. All 22 manual style choices passed the fixture check. DSP tests covered 44.1 and 48 kHz. |
| Club | 174 queue checks, 406 runtime checks and 70 scoring checks passed per tested configuration. Archived device replays were unavailable. |
| iPhone simulator | Opened the actual mod menu using a test-only shortcut at the login screen, enabled mixing, inspected style choices and opened Recent transitions. The demo is a silent screen recording. The test shortcut is absent from the IPA. |
| Signed-out playback | With mixing enabled, three individual track links led to Spotify’s sign-in prompt. No track started and no Auto mix badge appeared. This is separate from testing a signed-in Free account. |
| Package | Reopened the IPA and checked 12 unsigned binaries in six bundles. The original Watch executables matched after removing their signatures. No personal provisioning profiles are included. |
| Open checks | The older SDK compatibility pass compiled 737 files. The stricter nullability check still fails on R27 code that may pass missing values into non-null parameters. The development driver also depends on private diagnostics headers. |
| Needs a device | Sign-in, live track transitions on Free and Premium, AirPlay and Watch pairing after re-signing. |

Run the focused checks from the repository root.

```sh
sh scripts/check.sh sources
sh harness/automix/account-session.sh
sh harness/automix/live-accent.sh
python3 harness/automix/multi-style-edits.py
AUTOMIX_SIMULATOR_UDID="YOUR_BOOTED_SIMULATOR_UDID" sh harness/automix/club-simulator.sh
```

If a mix drops out after editing the queue, please include the two tracks, the edit, the audio route and whether playing a new playlist brought mixing back. Leave account details, device identifiers and signing files out of reports.
