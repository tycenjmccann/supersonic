#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs a block and turns an Objective-C exception into an error.
/// AVAudioEngine raises exceptions, which Swift cannot catch, when formats do
/// not match or the audio hardware changed underneath it.
FOUNDATION_EXPORT BOOL SonicTry(void (NS_NOESCAPE ^block)(void), NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END
