#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN
// AVAudioEngine can raise NSException when a device disappears in the
// interval between querying its format and installing the tap.
BOOL TLInstallInputTap(AVAudioInputNode *input, AVAudioFormat *format, AVAudioNodeTapBlock tap);
BOOL TLStartInputEngine(AVAudioEngine *engine);
void TLStopInputEngine(AVAudioEngine *engine);
NS_ASSUME_NONNULL_END
