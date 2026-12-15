#import <UIKit/UIKit.h>

#if TARGET_OS_SIMULATOR || (defined(ZOOGET_CATALOG_PILOT) && ZOOGET_CATALOG_PILOT == 1)
NS_ASSUME_NONNULL_BEGIN

/// Host for the bundled catalog. All calls and callbacks are on the main thread.
@interface ZGCatalogView : UIView
@property (nonatomic, copy, nullable) void (^onReady)(NSString *surfaceID, NSString *revision);
@property (nonatomic, copy, nullable) void (^onRefresh)(NSString *surfaceID, NSString *revision);
@property (nonatomic, copy, nullable) void (^onDelta)(NSString *surfaceID, NSString *revision,
                                                   NSString *productID, NSInteger delta);
@property (nonatomic, copy, nullable) void (^onDetails)(NSString *surfaceID, NSString *revision,
                                                      NSString *productID);
@property (nonatomic, copy, nullable) void (^onFavourite)(NSString *surfaceID, NSString *revision,
                                                        NSString *productID);
@property (nonatomic, copy, nullable) void (^onFailure)(NSString *surfaceID);
- (void)applyProperties:(NSDictionary<NSString *, id> *)properties NS_SWIFT_NAME(apply(properties:));
- (void)invalidate;
@end

NS_ASSUME_NONNULL_END
#endif
