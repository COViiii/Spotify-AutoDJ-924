<p align="center">
  <a href="docs/covi/player-307.png"><img src="docs/covi/player-307.png" width="30%" alt="Da Se Nađemo Na Pola Puta by Neda Ukraden with the Auto mix badge below the progress bar"></a>
  &nbsp; <a href="docs/covi/lyrics-305.png"><img src="docs/covi/lyrics-305.png" width="30%" alt="A highlighted line in the full-screen lyrics for Alkohola Litar"></a>
  &nbsp; <a href="docs/covi/mixing-305.png"><img src="docs/covi/mixing-305.png" width="30%" alt="Smart AutoDJ with the new white accent and dark switch thumb"></a>
</p>

<p align="center">
  <strong>Spotify 9.2.4 &nbsp; · &nbsp; Vitrine Beta 30 &nbsp; · &nbsp; Covi 30.9 beta &nbsp; · &nbsp; iPhone + Apple Watch</strong>
</p>
<p align="center">
  <a href="https://github.com/COViiii/Spotify-AutoDJ-924/releases/tag/v1.0.0-beta.30.9"><strong>Download the unsigned 30.9 IPA</strong></a> &nbsp; · &nbsp;
  <a href="#inside-the-app">Screenshots</a> &nbsp; · &nbsp;
  <a href="#all-22-autodj-transitions">22 transitions</a> &nbsp; · &nbsp;
  <a href="https://github.com/COViiii/Spotify-AutoDJ-924/issues/new/choose">Feedback &amp; collaboration</a>
</p>

# Covi Spotify

I wanted **Spotify with an Apple Music–style player**. I love opening the lyrics and watching the words light up over the colors of the album cover, then pulling up the queue without leaving the player.

Covi Spotify is basically [Vitrine Beta 30](https://github.com/My-Name-Is-Jeff/vitrine/releases/tag/v1.0.0-beta.30) with the things I added to make it a little better for the way I listen. Vitrine deserves the credit for the glass interface, lyrics, ad blocking and a lot of the customization below. **Smart AutoDJ is my favorite addition.** I also changed the mod menu, added controls for individual mixes, added AirPlay timing controls, and kept the R27 Apple Watch package.

**30.9 beta** · [Watch the tab bar open mid-scroll](docs/covi/Covi-30.9-scroll.mp4). Drag down slightly to bring the tabs back, even if the list is still moving or you’ve just reached the bottom. You can change direction without lifting your finger. Swiping sideways through albums leaves the tabs alone.

**30.8** · The [mini player and tabs](docs/covi/search-308.png) use lighter glass and larger controls. Scroll down to [collapse the bar](docs/covi/collapsed-308.png), then drag back a little to [reopen it mid-list](docs/covi/expanded-308.png). You can still turn on Compact mini player. The top search result now separates the song title and artist from the duration.

**AutoDJ** · Hold [**Auto mix**](docs/covi/AutoDJ-30.7.png) to see the style and planned length, where the transition begins in the first song and where it ends in the next. The panel shows the incoming cue separately. The timestamps refer to each song’s own clock. The last mix lists the observed overlap separately from the plan.

Open [More (⋯)](docs/covi/menu-308.png) in the player and look for the circled **×** next to **Not this song**. It appears when Spotify or Vitrine DJ offers that action. You can also share a track manually from this menu. Taking a screenshot leaves the player open. A tap on the cover no longer opens the full-screen artwork viewer.

**Player appearance** · White is the default accent. A dark thumb makes an enabled white switch easy to read. The progress bar glows white while songs mix. Artwork stays with the outgoing song until the handoff, even when the incoming video is already in the cache. When a planned mix falls back to an ordinary track change, the cover and clock move on together instead of waiting at 0:00.

**Autoplay and AutoDJ** · Autoplay supplies the next song. AutoDJ mixes a pair when it can confirm the transition. The queue reconnects after sign-in and can show upcoming tracks while Spotify loads the editable list. With Autoplay on, Covi can ask Spotify for one recommendation if a new music queue stays empty. It checks the queue again before adding anything. A manual clear, repeat, a sleep timer or remote playback can prevent this.

**Player controls** · The player keeps Previous, Play and Next in the center. Find Shuffle and Repeat in the menu. Lyrics line starts off. The mini player leaves the device picker in the full player. Home shortcuts lose their outlines and the bottom bar keeps its tint when you scroll. AutoDJ can prepare a transition between two confirmed neighbors in a Vitrine DJ set, pausing for introductions and skipped intros.

**Does AutoDJ need Premium?** Covi has no subscription check for AutoDJ as of 30.1. **You still need to sign in.** Opening tracks while signed out brings up Spotify’s login prompt. Spotify still decides what your account can play, and some pairs may play without a transition. I’d especially love feedback from Free listeners about which pairs actually mix.

## Inside the app

[Watch 11 seconds of the player and synced lyrics](docs/covi/Covi-Player-30.5.mp4) · [First song](docs/covi/player-305.png) · [Autoplay recommendation](docs/covi/next-305.png)

These screenshots come from Covi running on a signed-in iPhone simulator. The featured player and mix panel are from 30.7. Lyrics and settings are from 30.5. On the Free test account, **Drugovi Budale** finished and Spotify started **Alkohola Litar** by itself. This pair used ordinary Autoplay. The first image shows **Da Se Nađemo Na Pola Puta** on a separate playlist. **Auto mix** means a transition was prepared. Only the audio check confirms two songs played together. The videos are silent.

<p align="center">
  <a href="docs/covi/menu-305.png"><img src="docs/covi/menu-305.png" width="30%" alt="Covi Spotify settings with Smart AutoDJ, karaoke and Stage"></a>
  &nbsp; <a href="docs/covi/next-305.png"><img src="docs/covi/next-305.png" width="30%" alt="Alkohola Litar starting as Spotify’s next recommendation"></a>
  &nbsp; <a href="docs/covi/controls-305.png"><img src="docs/covi/controls-305.png" width="30%" alt="AutoDJ advanced settings and feedback"></a>
</p>

[Watch Marakana change to Sledeca in 30.6](docs/covi/Covi-Handoff-30.6.mp4) · [Nije svejedno](docs/covi/before-306.png) · [Marakana](docs/covi/after-306.png) · [Sledeca](docs/covi/next-306.png)

The older settings screens below are from the 30.1 release. Tap any image to see it at full resolution.

<p align="center">
  <a href="docs/covi/appearance.png"><img src="docs/covi/appearance.png" width="30%" alt="Appearance settings with fonts and custom accent colors"></a>
  &nbsp; <a href="docs/covi/privacy.png"><img src="docs/covi/privacy.png" width="30%" alt="Hide ads, hide Premium offers, telemetry and link cleaning switches"></a>
  &nbsp; <a href="docs/covi/lock-screen.png"><img src="docs/covi/lock-screen.png" width="30%" alt="Lock screen lyrics, translations and Save with the star"></a>
</p>

### Make it yours

| Feature | What you can do |
| --- | --- |
| **Player & queue** | Switch between Spotify’s native layout and the optional glass redesign. Open the queue where the cover sits, rearrange songs, customize player rows, and pick animated art, a visualizer or a different player skin. |
| **Lyrics** | Follow words as they’re sung, open full-screen lyrics, change sources, import LRC files, see translations, romanization or furigana, and share lines. Timing depends on the song and source. |
| **Appearance & navigation** | Choose an accent, font, black background and icon. Change the tab bar, mini player, start page and shortcuts. Customize Home, Search, Library, playlists, albums and artists. Options vary by layout. |
| **Ad blocking** | In **Premium, ads & privacy**, turn on **Hide ads** and **Hide Premium offers** separately. You can also hide the opening ad, individual prompts and, in the native layout, the Search video carousel. Restart after changing the ad switches. Coverage varies. |
| **Privacy** | Clean tracking parameters from shared links, limit telemetry, block automatic Jam invitations and review the counters. Spotify still receives events used for Recents. |
| **Podcasts** | Use SponsorBlock to skip community-marked segments, trim silence and customize jump intervals. |
| **Vitrine DJ** | Start a personalized set, request songs, adjust spoken introductions and choose whether the DJ learns from a listening session. Vitrine DJ picks songs. AutoDJ handles the transitions between them. |
| **Listening stats** | Explore top tracks and artists, time spent listening, play counts and listening habits by period. |
| **Lock screen & Live Activity** | Show the current lyric or translation, progress, artwork and playback controls. On iOS 26, use the star to add or remove a song from Liked Songs. |
| **AirPods & haptics** | Assign nods and head shakes on compatible AirPods, tune their sensitivity and customize vibration feedback. |
| **Apple Watch** | The build keeps the R27 companion, widget and intents. Your signer needs to keep and provision them. Pairing and sign-in after re-signing are unverified. |
| **Settings & tools** | Search the mod menu, switch its language, back up preferences, check for updates and explore Labs. Some optional providers need your own API key. |

### Sound, karaoke and Stage

<p align="center">
  <a href="docs/covi/effects.png"><img src="docs/covi/effects.png" width="30%" alt="Audio effects, headphone presets and output limiter"></a>
  &nbsp; <a href="docs/covi/karaoke.png"><img src="docs/covi/karaoke.png" width="30%" alt="Karaoke with Sing along, Original and Vocals only"></a>
  &nbsp; <a href="docs/covi/stage.png"><img src="docs/covi/stage.png" width="30%" alt="Stage venue picker, echo and stereo width"></a>
</p>

- **Karaoke** lets you switch between Sing along, Original and Vocals only, choose a part and keep backing vocals. Choose Best quality, Light, Instruments or Combined. Starting with 30.2, Ultra is no longer bundled.
- **Stage** places the voice and band around you. Choose Studio, Club, Concert hall or Open air, then adjust echo, stereo width and optional AirPods head tracking.
- **AirPlay calibration** remembers lyric timing for each speaker or group. Tap along to calibrate or enter a delay. Vocal processing over AirPlay is experimental.
- **Playback** has per-song speed and pitch settings, matched local lossless playback, headphone profiles and output presets. Adjust gain, limiter threshold, release and channel balance separately.

<details>
<summary><strong>All 12 audio effects</strong> · EQ, headphone correction, ambience and more</summary>

| Audio effect | What it changes |
| --- | --- |
| **Multiband compander** | Controls how much the loud and quiet parts stand out across different frequencies. |
| **Bass boost** | Adds weight to the low end. |
| **Equalizer** | Adjusts 15 frequency bands, with presets for a quick start. |
| **Graphic EQ** | Applies a custom curve, including AutoEq headphone corrections. |
| **Convolver** | Recreates the sound of a recorded room or speaker using an impulse response. |
| **ViPER DDC** | Loads headphone correction files. |
| **Liveprog** | Runs custom audio effects written in EEL. |
| **Reverb** | Adds the sound of a room around the music. |
| **Stereo widening** | Makes the stereo image broader or narrower. |
| **Crossfeed** | Blends a little of each channel into the opposite ear for a softer headphone sound. |
| **Analog modeling** | Adds warmth inspired by a tube amplifier. |
| **Ambient sound** | Layers rain, waves or noise underneath the music. |

</details>

## Smart AutoDJ

[Watch the 30.1 menu demo](docs/covi/Covi-AutoDJ-demo.mp4) · [Covi menu](docs/covi/menu-305.png) · [Mix settings](docs/covi/mixing-305.png) · [Advanced controls](docs/covi/controls-305.png)

I built this for the moment when the next bassline comes in and you realize the song has already changed. Some tracks sound best with a long overlap. Others just need a beat roll or a little echo on the last word.

1. Open the profile drawer and tap **Covi Spotify → AutoDJ → Enable mixing**.
2. Choose **Smart AutoDJ → Automatic → Long overlap**. Restart after setup, then let two tracks play through on your iPhone.
3. Look for **Auto mix** when a transition is ready and **Mixing** when it starts. The native player shows the status. In **Redesigned UI**, hold the badge for more controls.

| Control | What it does |
| --- | --- |
| **Mix now / Mix Again** | Swipe slowly left on the cover to start a prepared mix. Replay a recent mix when available, or restart the incoming song during the handoff. |
| **Style & intensity** | Pick a style for this song before the mix begins. The next one returns to Automatic. Choose 25%, 50%, 75% or 100% for added effects and vocal layers. |
| **Club autoplay** | Can bring a better-fitting autoplay recommendation forward. Your current mix, manually queued tracks, playlists and albums keep their order. Choose **Spotify** to keep all recommendations in order too. |
| **Favorites & learning** | Regenerate an upcoming transition, save a favorite for the pair, pause local learning or reset style history. |
| **Recent transitions** | Review cue points, tempo, keys, energy and overlap where available. Preview timing, choose a style for the next time these songs meet or block that pair. Matching local recordings can provide an audio preview. |
| **Fine tuning** | Choose Adaptive or Long overlap, set a tempo stretch limit, keep gapless albums intact or opt into mixing them, and reuse saved karaoke vocal analysis. A separate Crossfade mode offers a fixed blend length. |

## All 22 AutoDJ transitions

**Automatic** chooses for you. For a manual choice, hold **Auto mix → Style** in the redesigned player. Some effects need suitable audio or vocal separation. When separate vocals are unavailable, the player can use a stereo blend instead.

| Listen for | What you’ll hear |
| --- | --- |
| **Bass Swap** | The first bassline steps out as the next one comes in. |
| **Beat Roll** | A short slice of the outgoing beat repeats just before the change. |
| **Echo Out** | The last words or drum hits trail off over the new track. |
| **Vocal Handoff** | One voice makes room for the next so the two leads are less likely to clash. |
| **Long Blend** | The first track fades gradually as the next one takes over. |
| **Drop Mix** | The first track pulls back just as the next beat hits. |
| **Fake Drop** | A quick dip creates a moment of suspense before the beat returns. |
| **Gate Chop** | The outgoing sound cuts in and out in rhythm. |
| **Reverse Slice** | A brief piece of the outgoing track plays backward. |
| **Reverb Out** | The last sound hangs in the air like the tail of a note in a big room. |
| **Dub Delay** | A series of spaced echoes bounces along with the beat. |
| **High Pass Sweep** | The bass falls away first, leaving the brighter parts of the outgoing track. |
| **Low Pass Sweep** | The highs fade first, giving the outgoing track a muffled sound. |
| **Flanger** | A sweeping, metallic sound moves through the transition. |
| **Pan Bounce** | The effect moves between your left and right channels. Try headphones. |
| **Tape Stop** | The outgoing sound slows down and drops in pitch like a tape winding to a stop. |
| **Spin Back** | A short backward spin sounds like a DJ pulling a record back. |
| **Mashup** | A vocal or melody from one song sits over the rhythm of the other. |
| **Double Drop** | The two songs hit their high-energy sections together. |
| **Hook Swap** | The hook of one song gives way to a hook from the other. |
| **Acapella Bridge** | The vocal comes forward between the two backing tracks. |
| **Extended Mashup** | The two songs stay layered for longer before the first one drops away. |

## Install the beta

Download the [unsigned IPA and SHA256SUMS](https://github.com/COViiii/Spotify-AutoDJ-924/releases/tag/v1.0.0-beta.30.9), [verify the checksum](docs/covi/BUILD.md#check-the-download), then sign with your own profile. Keep the nested apps and extensions for Watch support. Open the profile drawer and choose **Covi Spotify**. For the Apple Music–style layout, turn on **Redesigned UI** and reopen the app.

The package targets iOS 16.1 or later. Live Activities need iOS 17. The glass redesign is built for iOS 26 and later. Some new controls use English in other languages.

**Beta notes** · Editing the queue can interrupt a mix. On a Premium iPhone running the 30.4 test build, the audio engine confirmed two sources playing together. Live mixing on Free, the new artwork handoff on a physical iPhone, AirPlay and Watch login still need device checks on 30.9. Removing bundled certificate files may affect BMW integration. [Build and test notes](docs/covi/BUILD.md) cover the simulator tests and remaining static-analysis warnings.

## Should I keep developing Covi?

What would make you keep using Covi? If you went back to another player, what made you switch? I’m especially interested in battery use during playback and how transitions sound on your usual playlists. [Tell me what you tried](https://github.com/COViiii/Spotify-AutoDJ-924/issues/new?template=app.yml). For AutoDJ, [send two tracks in order](https://github.com/COViiii/Spotify-AutoDJ-924/issues/new?template=transition.yml) and the moment you noticed the switch. A great mix helps as much as an awkward one.

Want to build something together? [Get in touch](https://github.com/COViiii/Spotify-AutoDJ-924/issues/new?template=collaboration.yml). I’d love to work with listeners, DJs, designers and iOS developers.

## Source and credits

The [mod source](tweak/Sources) is available under [GPL-3.0](LICENSE). [Build the module](docs/covi/BUILD.md) or browse the [AutoDJ tests](harness/automix). Spotify’s app and service are separate from the mod source. Covi Spotify is an independent project with no Spotify affiliation.

Based on [Vitrine Beta 30](https://github.com/My-Name-Is-Jeff/vitrine/releases/tag/v1.0.0-beta.30) by My-Name-Is-Jeff and contributors, a fork of [spoti.pw 0.21.1](https://github.com/skopevoj/spoti.pw/tree/c790445) by Vojtěch Škopek. Thanks to [Theos](https://theos.dev), [cyan](https://github.com/asdfzxcvbn/pyzule-rw), [EeveeSpotify Reincarnated](https://github.com/SideloadLabs/EeveeSpotifyReincarnated), [Clover](https://github.com/SpyGdev/Clover) and the [AMLL lyrics contributors](https://github.com/amll-dev/amll-ttml-db).
