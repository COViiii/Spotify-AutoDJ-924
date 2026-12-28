<p align="center">
  <img src="docs/covi/Covi-Spotify-AutoDJ.png" width="100%" alt="Covi Spotify and AutoDJ in the iPhone simulator, with Smart AutoDJ, long overlap and Club enabled">
</p>

<p align="center">
  <strong>Spotify 9.2.4 &nbsp; · &nbsp; Vitrine Beta 30 &nbsp; · &nbsp; AutoDJ R27 &nbsp; · &nbsp; iPhone + Apple Watch</strong>
</p>
<p align="center">
  <a href="https://github.com/COViiii/Spotify-AutoDJ-924/releases/tag/v1.0.0-beta.30"><strong>Get the unsigned IPA</strong></a> &nbsp; · &nbsp;
  <a href="docs/covi/Covi-AutoDJ-demo.mp4">Watch the menu demo</a> &nbsp; · &nbsp;
  <a href="https://github.com/COViiii/Spotify-AutoDJ-924/issues/new?template=transition.yml">Send a track pair</a> &nbsp; · &nbsp;
  <a href="https://github.com/COViiii/Spotify-AutoDJ-924/issues/new?template=collaboration.yml">Collaborate</a>
</p>

# Covi Spotify

**AutoDJ is my favorite part of Covi Spotify.** I built it for that moment when the bass from the next song comes in and you realize the track has already changed. Smart AutoDJ listens for a good place to bring the two songs together. Some pairs get a long blend. Others work better with a quick cut or a little echo.

| Listen for | What you’ll hear |
| --- | --- |
| **Bass Swap** | The first bassline steps out as the next one comes in. |
| **Beat Roll** | A short slice of the outgoing beat repeats just before the change. |
| **Echo Out** | The last words or drum hits trail off over the new track. |
| **Vocal Handoff** | One voice makes room for the next, so the two leads are less likely to clash. |

## Try your first mix

1. Sign the [unsigned beta](https://github.com/COViiii/Spotify-AutoDJ-924/releases/tag/v1.0.0-beta.30) with your own profile and install it. AutoDJ requires **Spotify Premium**.
2. Open the profile drawer and tap **Covi Spotify → AutoDJ → Enable mixing**.
3. Pick **Smart AutoDJ**, leave **Transition style** on **Automatic** and try **Long overlap**. Restart the app after setup.
4. Play a playlist on your iPhone and let two tracks run into each other. **Auto mix** means a transition is ready. **Mixing** means it has started. Some tracks play through without an effect.

**Club** can change the order of upcoming autoplay recommendations. It leaves your manual queue, playlists and albums in order. Choose **Spotify** under **Autoplay order** to keep recommendations in their original order too.

With **Redesigned UI** enabled, hold the **Auto mix** or **Mixing** badge for the player controls. You can choose from 22 styles or stay on Automatic. A slow swipe left on the artwork brings up **Mix now** when available. The native player shows the status only.

<p align="center">
  <a href="docs/covi/covi-menu.png"><img src="docs/covi/covi-menu.png" width="36%" alt="Covi Spotify menu with the AutoDJ waveform and audio controls"></a>
  &nbsp; &nbsp;
  <a href="docs/covi/covi-autodj.png"><img src="docs/covi/covi-autodj.png" width="36%" alt="AutoDJ settings showing Smart AutoDJ, Automatic, Long overlap and Club"></a>
</p>
<p align="center"><em>Captured in the iPhone 17 Pro simulator. Tap either screen for full resolution.</em></p>

## Tell me where the mix landed

Send me **two songs in order** and the moment you noticed the change. Did the vocal cut off too early? Did the kick land exactly where you wanted it? Both help. You can find the last pair in **AutoDJ → Recent transitions**.

[Share listening notes](https://github.com/COViiii/Spotify-AutoDJ-924/issues/new?template=transition.yml) or [start a collaboration](https://github.com/COViiii/Spotify-AutoDJ-924/issues/new?template=collaboration.yml). I’d love to work with DJs, listeners, designers and iOS developers. A pair of songs and an idea are enough to get started.

## Before you install

- **iPhone** · The package targets iOS 16.1 or later. Live Activities require iOS 17. The optional Redesigned UI is built for iOS 26 and later. Some new controls use English in other languages.
- **Apple Watch** · The R27 companion, widget and intents are included. Keep the Watch app and extensions when signing. Your signer must provision the nested apps, keep their bundle IDs related and update the Watch companion ID if you rename the iPhone app. Pairing and login with a new signature are unverified.
- **Beta limitations** · Editing the queue can interrupt a mix. If it does, start a fresh playlist and tell me what changed. BMW integration may be affected by the removal of bundled certificate files. This build includes the Ultra karaoke model.
- **Testing** · The menu was opened with a simulator test helper, without logging in. The screenshots and silent clip show real controls. Live music playback with a Premium account, AirPlay and Watch login still need device tests on this build. [Build and test notes](docs/covi/BUILD.md) cover the checks and remaining warnings.

## Source and credits

The [mod source](tweak/Sources) is available under [GPL-3.0](LICENSE). [Build the module](docs/covi/BUILD.md) or browse the [AutoDJ tests](harness/automix). Spotify’s app and service are separate from the mod source. Covi Spotify is an independent project with no Spotify affiliation.

Based on [Vitrine Beta 30](https://github.com/My-Name-Is-Jeff/vitrine/releases/tag/v1.0.0-beta.30) by My-Name-Is-Jeff and contributors, a fork of [spoti.pw 0.21.1](https://github.com/skopevoj/spoti.pw/tree/c790445) by Vojtěch Škopek. Thanks to [Theos](https://theos.dev), [cyan](https://github.com/asdfzxcvbn/pyzule-rw), [EeveeSpotify Reincarnated](https://github.com/SideloadLabs/EeveeSpotifyReincarnated), [Clover](https://github.com/SpyGdev/Clover) and the [AMLL lyrics contributors](https://github.com/amll-dev/amll-ttml-db).
