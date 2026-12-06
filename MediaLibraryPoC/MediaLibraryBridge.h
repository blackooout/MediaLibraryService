#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^MediaLibraryBridgeCompletion)(NSURL * _Nullable directoryURL,
                                             NSError * _Nullable error);

@interface MediaLibraryBridge : NSObject

- (void)loadBrokeredDirectoryForFixtureNamed:(NSString *)fixtureName
                                  completion:(MediaLibraryBridgeCompletion)completion;
- (void)refreshBrokeredDirectoryWithCompletion:(MediaLibraryBridgeCompletion)completion;
- (void)cancel;

@end

NS_ASSUME_NONNULL_END
