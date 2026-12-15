#import "SonicAudioObjC.h"

BOOL SonicTry(void (NS_NOESCAPE ^block)(void), NSError **error) {
    @try {
        block();
        return YES;
    } @catch (NSException *exception) {
        if (error) {
            NSString *reason = exception.reason ?: exception.name;
            *error = [NSError errorWithDomain:@"SonicAudio" code:1 userInfo:@{NSLocalizedDescriptionKey : reason}];
        }
        return NO;
    }
}
