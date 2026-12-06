#import "MediaLibraryBridge.h"
#import <objc/runtime.h>

@import MediaLibrary;

@protocol MediaLibraryServiceRootRefresh
- (void)rootGroupForMediaSource:(NSString *)sourceIdentifier;
@end

static NSString * const MediaLibraryBridgeErrorDomain = @"com.research.media-library-poc.bridge";

@interface MediaLibraryBridge ()
@property(nonatomic, strong) MLMediaLibrary *library;
@property(nonatomic, copy) NSString *fixtureName;
@property(nonatomic, copy, nullable) MediaLibraryBridgeCompletion completion;
@property(nonatomic, strong) NSTimer *pollTimer;
@end

@implementation MediaLibraryBridge

- (void)loadBrokeredDirectoryForFixtureNamed:(NSString *)fixtureName completion:(MediaLibraryBridgeCompletion)completion {
    NSAssert(NSThread.isMainThread, @"Media Library is exptected to be loaded on the main thread");

    self.fixtureName = fixtureName;
    self.completion = completion;

    NSDictionary *options = @{
        MLMediaLoadSourceTypesKey: @(MLMediaSourceTypeMovie),
        MLMediaLoadIncludeSourcesKey: @[MLMediaSourceMoviesFolderIdentifier],
        MLMediaLoadFoldersKey: @[MLMediaLoadMoviesFolder]
    };

    self.library = [[MLMediaLibrary alloc] initWithOptions:options];
    (void)self.library.mediaSources;
    self.pollTimer = [NSTimer scheduledTimerWithTimeInterval:0.20
                                                     target:self
                                                   selector:@selector(timerFired:)
                                                   userInfo:nil
                                                    repeats:YES];
    [self pollForBrokeredDirectory];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf.completion) {
            return;
        }
        NSError *error = [NSError errorWithDomain:MediaLibraryBridgeErrorDomain
                                             code:1
                                         userInfo:@{
            NSLocalizedDescriptionKey: @"MediaLibraryService did not expose the seed directory before the timeout"
        }];
        [strongSelf finishWithURL:nil error:error];
    });
}

- (void)refreshBrokeredDirectoryWithCompletion:(MediaLibraryBridgeCompletion)completion {
    NSAssert(NSThread.isMainThread, @"Media Library is expected to be refreshed on the main thread");

    MLMediaSource *source = self.library.mediaSources[MLMediaSourceMoviesFolderIdentifier];
    Ivar implementationIvar = class_getInstanceVariable(MLMediaLibrary.class, "_impl");
    id implementation = implementationIvar ? object_getIvar(self.library, implementationIvar) : nil;
    NSXPCConnection *connection = [implementation valueForKey:@"connection"];
    if (!source || !connection) {
        NSError *error = [NSError errorWithDomain:MediaLibraryBridgeErrorDomain
                                             code:3 userInfo:@{
            NSLocalizedDescriptionKey: @"Media Library refresh connection is missing"
        }];
        completion(nil, error);
        return;
    }

    __block BOOL completed = NO;
    id<MediaLibraryServiceRootRefresh> proxy = [connection
        remoteObjectProxyWithErrorHandler:^(NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!completed) {
                    completed = YES;
                    completion(nil, error);
                }
            });
        }];
    [proxy rootGroupForMediaSource:source.mediaSourceIdentifier];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(750 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        if (completed) { return; }
        completed = YES;
        MLMediaGroup *group = [weakSelf findBrokerGroup:source.rootMediaGroup];
        if (group.URL) {
            completion(group.URL, nil);
        } else {
            NSError *error = [NSError errorWithDomain:MediaLibraryBridgeErrorDomain
                                                 code:4 userInfo:@{
                NSLocalizedDescriptionKey: @"refreshed Media Library group has no url"
            }];
            completion(nil, error);
        }
    });
}

- (void)timerFired:(NSTimer *)timer {
    [self pollForBrokeredDirectory];
}

- (void)pollForBrokeredDirectory {
    if (!self.completion) {
        return;
    }

    MLMediaSource *source = self.library.mediaSources[MLMediaSourceMoviesFolderIdentifier];
    MLMediaGroup *group = [self findBrokerGroup:source.rootMediaGroup];
    if (group.URL) {
        [self finishWithURL:group.URL error:nil];
    }
}

- (MLMediaGroup * _Nullable)findBrokerGroup:(MLMediaGroup * _Nullable)group {
    if (!group) {
        return nil;
    }

    NSString *expectedSuffix = [self.fixtureName stringByAppendingPathComponent:@"broker-dir"];
    NSString *identifier = group.identifier ?: @"";
    NSString *path = group.URL.path ?: @"";
    
    BOOL matchesBroker = [identifier hasSuffix:expectedSuffix] || [path hasSuffix:expectedSuffix];
    if (matchesBroker) { return group; }

    (void)group.mediaObjects;
    for (MLMediaGroup *childGroup in group.childGroups ?: @[]) {
        MLMediaGroup *match = [self findBrokerGroup:childGroup];
        if (match) { return match; }
    }
    return nil;
}

- (void)finishWithURL:(NSURL * _Nullable)url error:(NSError * _Nullable)error {
    MediaLibraryBridgeCompletion completion = self.completion;
    if (!completion) {
        return;
    }
    self.completion = nil;
    [self.pollTimer invalidate];
    self.pollTimer = nil;
    completion(url, error);
}

- (void)cancel {
    [self.pollTimer invalidate];
    self.pollTimer = nil;
    self.completion = nil;
    self.library = nil;
}

@end
