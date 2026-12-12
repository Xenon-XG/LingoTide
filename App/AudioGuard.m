#import "AudioGuard.h"

BOOL TLInstallInputTap(AVAudioInputNode *input, AVAudioFormat *format, AVAudioNodeTapBlock tap) {
    @try {
        [input installTapOnBus:0 bufferSize:1024 format:format block:tap];
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}
BOOL TLStartInputEngine(AVAudioEngine *engine) {
    @try {
        NSError *failure = nil;
        [engine prepare];
        return [engine startAndReturnError:&failure];
    } @catch (NSException *exception) {
        return NO;
    }
}
void TLStopInputEngine(AVAudioEngine *engine) {
    @try {
        [engine stop];
    } @catch (NSException *exception) {
        // A route may disappear between an interruption and the stop request.
    }
    @try {
        [engine.inputNode removeTapOnBus:0];
    } @catch (NSException *exception) {
        // The input can already have been invalidated by a media reset.
    }
}
