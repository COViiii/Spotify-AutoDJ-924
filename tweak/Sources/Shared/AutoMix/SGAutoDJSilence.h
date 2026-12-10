#import <Foundation/Foundation.h>
// Main-thread control only. The installed raw-source observer is optional, read-only, and process
// lifetime. Disabled until enabled; no automatic skip, seek, source selector or Sing stage here.
void SGAutoDJSilenceInstall(void);
void SGAutoDJSilenceSetEnabled(BOOL enabled);
// Call on occurrence/queue/control-policy changes, seek, pause, route change and incompatible mode.
// A generation change makes already-running observations stale; no RT wait or data-race reset.
void SGAutoDJSilenceReset(void);
// Fresh raw-source evidence; unknown on unsupported format/error/native silence/stall or age>.3s.
// Source frame is never equated to Spotify track position. Caller must use fresh native progress,
// same occurrence, no Sing/Lossless, normal local playback and a once-per-occurrence action latch.
// Keys: known, quietSeconds, heardSeconds, lastAgeSeconds (-1 if never observed), epoch, generation.
NSDictionary *SGAutoDJSilenceSnapshot(void);
