// Narrow audio-only contract for consumers that need mixer identity or source
// epoch without importing the player UI declarations in SpeedPitch.h.
#import <AudioToolbox/AudioToolbox.h>

#ifdef __cplusplus
extern "C" {
#endif

uint64_t SGPlayerSourceEpoch(void);
AudioUnit SGPlayerMusicOutput(void);

#ifdef __cplusplus
}
#endif
