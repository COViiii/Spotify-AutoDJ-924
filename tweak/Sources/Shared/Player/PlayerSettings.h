// Settings of the player that hold for either look.
#import <UIKit/UIKit.h>

UIViewController *SGLockScreenWidgetPage(void);

// Switch to video hidden from the player under either look (VideoSwitch.x), once its row, which shows the chip, is switched off.
#define SGKeyHideVideoSwitch @"spotifyglass.hide.videoSwitch"

// A video keeps playing in the system's small window outside Spotify, under either look (VideoPiP.x). On until switched off.
#define SGKeyPictureInPicture @"spotifyglass.pictureInPicture"
// Whether the player shows a video now, which has the small window before the lyrics (Shared/LyricsPiP). Main thread.
BOOL SGPlayerVideoShowing(void);

// Long pauses in podcasts and audiobooks play shorter, under either look (TrimSilence.x). Off until switched on.
#define SGKeyTrimSilence @"spotifyglass.trimSilence"
#define SGKeyTrimSilenceSaved @"spotifyglass.trimSilence.saved"   // seconds
void SGTrimSilenceChanged(void);

// The lock screen widget's "Video available" under a music video or a video podcast taken away, under either
// look: Spotify's two flags for it forced off (LockScreenVideoLabel.m). The row reads Video available, on until switched off.
#define SGKeyHideLockScreenVideoLabel @"spotifyglass.hide.lockScreenVideoLabel"

@class SGModSection;
SGModSection *SGTrimSilenceSection(void);
SGModSection *SGEpisodeStepSection(void);
SGModSection *SGDJSettingsSection(void);
