#import "CatalogPilot-Bridging-Header.h"

#if TARGET_OS_SIMULATOR || (defined(ZOOGET_CATALOG_PILOT) && ZOOGET_CATALOG_PILOT == 1)
#import <React/RCTBridgeModule.h>
#import <React/RCTDefaultReactNativeFactoryDelegate.h>
#import <React/RCTDevMenu.h>
#import <React/RCTSurfaceHostingProxyRootView.h>

// Only RN core is linked. No Expo delegate, third-party components, payment
// modules or generated app dependency provider belong to this runtime.
@interface ZGCatalogDependencies : NSObject <RCTDependencyProvider>
@end

@implementation ZGCatalogDependencies
- (NSArray *)imageURLLoaderClassNames { return @[]; }
- (NSArray *)imageDataDecoderClassNames { return @[]; }
- (NSArray *)URLRequestHandlerClassNames { return @[]; }
- (NSArray *)unstableModulesRequiringMainQueueSetup { return @[]; }
- (NSDictionary *)thirdPartyFabricComponents { return @{}; }
- (NSDictionary *)moduleProviders { return @{}; }
@end

@interface ZGCatalogDelegate : RCTDefaultReactNativeFactoryDelegate
@end

@implementation ZGCatalogDelegate
- (NSURL *)bundleURL {
    return [NSBundle.mainBundle URLForResource:@"main" withExtension:@"jsbundle"];
}
@end

// The factory owns the shared runtime and holds its delegate weakly. No
// window, controller, screen callbacks or customer state live on the delegate.
static RCTReactNativeFactory *CatalogFactory(void) {
    static ZGCatalogDelegate *delegate;
    static RCTReactNativeFactory *factory;
    if (!factory) {
        delegate = [ZGCatalogDelegate new];
        delegate.dependencyProvider = [ZGCatalogDependencies new];
        factory = [[RCTReactNativeFactory alloc] initWithDelegate:delegate];
    }
    return factory;
}

// Each presentation receives a fresh, opaque surface ID from the native host.
// All lookups occur at delivery time, after switching to the main queue.
static NSMapTable<NSString *, ZGCatalogView *> *CatalogViews(void) {
    static NSMapTable<NSString *, ZGCatalogView *> *views;
    if (!views) views = [NSMapTable strongToWeakObjectsMapTable];
    return views;
}

@interface ZGCatalogView ()
@property (nonatomic, copy) NSString *surfaceID;
@property (nonatomic, copy) NSDictionary<NSString *, id> *snapshot;
@property (nonatomic, strong) RCTSurfaceHostingProxyRootView *root;
@property (nonatomic) BOOL invalidated;
- (void)fail:(NSString *)surfaceID;
@end

@implementation ZGCatalogView

- (void)applyProperties:(NSDictionary<NSString *, id> *)properties {
    if (self.invalidated || [self.snapshot isEqualToDictionary:properties]) return;
    NSString *identifier = properties[@"surfaceID"];
    if (![identifier isKindOfClass:NSString.class] || identifier.length == 0) {
        [self fail:self.surfaceID ?: @""];
        return;
    }
    NSString *revision = properties[@"revision"];
    ZGCatalogView *registered = [CatalogViews() objectForKey:identifier];
    if ((registered && registered != self) || ![revision isKindOfClass:NSString.class] || !revision.length ||
        ![NSJSONSerialization isValidJSONObject:properties]) {
        [self fail:identifier];
        return;
    }
    if (![self.surfaceID isEqualToString:identifier]) [self unmount];
    self.surfaceID = identifier;
    self.snapshot = properties;
    [CatalogViews() setObject:self forKey:identifier];

    @try {
        if (self.root) {
            self.root.appProperties = self.snapshot;
            return;
        }
        NSURL *bundle = [NSBundle.mainBundle URLForResource:@"main" withExtension:@"jsbundle"];
#if DEBUG && TARGET_OS_SIMULATOR
        if ([NSProcessInfo.processInfo.arguments containsObject:@"--catalog-no-bundle"]) bundle = nil;
#endif
        if (!bundle.isFileURL || ![NSFileManager.defaultManager isReadableFileAtPath:bundle.path]) {
            [self fail:identifier];
            return;
        }
        UIView *view = [CatalogFactory().rootViewFactory
            viewWithModuleName:@"ZooGetCatalog"
             initialProperties:self.snapshot
                 launchOptions:nil
           bundleConfiguration:[[RCTBundleConfiguration alloc] initWithBundleFilePath:bundle]
          devMenuConfiguration:[RCTDevMenuConfiguration defaultConfiguration]];
        if (![view isKindOfClass:RCTSurfaceHostingProxyRootView.class]) {
            [self fail:identifier];
            return;
        }
        self.root = (RCTSurfaceHostingProxyRootView *)view;
        view.frame = self.bounds;
        view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        view.backgroundColor = UIColor.clearColor;
        [self addSubview:view];
    } @catch (NSException *exception) {
        // Keep runtime errors and bundle contents out of customer-facing diagnostics.
        [self fail:identifier];
    }
}

- (void)unmount {
    if (self.surfaceID && [CatalogViews() objectForKey:self.surfaceID] == self) {
        [CatalogViews() removeObjectForKey:self.surfaceID];
    }
    self.surfaceID = nil;
    self.snapshot = nil;
    [self.root removeFromSuperview];
    [self.root.surface stop];
    self.root = nil;
}

- (void)fail:(NSString *)identifier {
    if (self.invalidated) return;
    self.invalidated = YES;
    [self unmount];
    // A synchronous mount failure may occur inside updateUIView.
    __weak ZGCatalogView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        void (^failure)(NSString *) = weakSelf.onFailure;
        if (failure) failure(identifier);
    });
}

- (void)invalidate {
    self.invalidated = YES;
    self.onReady = nil;
    self.onDelta = nil;
    self.onRefresh = nil;
    self.onDetails = nil;
    self.onFavourite = nil;
    self.onFailure = nil;
    [self unmount];
}

@end

// An action may have been queued before a refresh or account change. Resolve
// its surface and product on the main queue against the latest native props.
static ZGCatalogView *CurrentView(NSString *surfaceID, NSString *revision) {
    if (![surfaceID isKindOfClass:NSString.class] || ![revision isKindOfClass:NSString.class]) return nil;
    ZGCatalogView *view = [CatalogViews() objectForKey:surfaceID];
    if (view.invalidated || ![view.surfaceID isEqualToString:surfaceID] ||
        ![view.snapshot[@"revision"] isEqualToString:revision]) return nil;
    return view;
}

static void WithCurrentProduct(NSString *surfaceID, NSString *revision, NSString *productID,
                               void (^action)(ZGCatalogView *)) {
    if (![productID isKindOfClass:NSString.class] || !productID.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        ZGCatalogView *view = CurrentView(surfaceID, revision);
        if (![view.snapshot[@"locked"] isEqual:@NO]) return;
        NSArray *products = view.snapshot[@"products"];
        if (![products isKindOfClass:NSArray.class]) return;
        for (NSDictionary *product in products) {
            if ([product isKindOfClass:NSDictionary.class] && [productID isEqual:product[@"id"]]) {
                action(view);
                return;
            }
        }
    });
}

@interface ZooGetCatalogEvents : NSObject <RCTBridgeModule>
@end

@implementation ZooGetCatalogEvents
RCT_EXPORT_MODULE(ZooGetCatalogEvents)

+ (BOOL)requiresMainQueueSetup { return NO; }

RCT_EXPORT_METHOD(ready:(NSString *)surfaceID revision:(NSString *)revision) {
    dispatch_async(dispatch_get_main_queue(), ^{
        ZGCatalogView *view = CurrentView(surfaceID, revision);
        if (view.onReady) view.onReady(surfaceID, revision);
    });
}

RCT_EXPORT_METHOD(refresh:(NSString *)surfaceID revision:(NSString *)revision) {
    dispatch_async(dispatch_get_main_queue(), ^{
        ZGCatalogView *view = CurrentView(surfaceID, revision);
        if (view.onRefresh && [view.snapshot[@"locked"] isEqual:@NO]) view.onRefresh(surfaceID, revision);
    });
}

RCT_EXPORT_METHOD(change:(NSString *)surfaceID revision:(NSString *)revision
                  productID:(NSString *)productID delta:(NSNumber *)delta) {
    if (![delta isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)delta) == CFBooleanGetTypeID() ||
        (delta.doubleValue != 1 && delta.doubleValue != -1)) return;
    WithCurrentProduct(surfaceID, revision, productID, ^(ZGCatalogView *view) {
        if (view.onDelta) view.onDelta(surfaceID, revision, productID, delta.integerValue);
    });
}

RCT_EXPORT_METHOD(details:(NSString *)surfaceID revision:(NSString *)revision productID:(NSString *)productID) {
    WithCurrentProduct(surfaceID, revision, productID, ^(ZGCatalogView *view) {
        if (view.onDetails) view.onDetails(surfaceID, revision, productID);
    });
}

RCT_EXPORT_METHOD(favourite:(NSString *)surfaceID revision:(NSString *)revision productID:(NSString *)productID) {
    WithCurrentProduct(surfaceID, revision, productID, ^(ZGCatalogView *view) {
        if (view.onFavourite && [view.snapshot[@"favouriteIDs"] isKindOfClass:NSArray.class]) {
            view.onFavourite(surfaceID, revision, productID);
        }
    });
}

RCT_EXPORT_METHOD(failed:(NSString *)surfaceID) {
    if (![surfaceID isKindOfClass:NSString.class]) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[CatalogViews() objectForKey:surfaceID] fail:surfaceID];
    });
}

@end
#endif
