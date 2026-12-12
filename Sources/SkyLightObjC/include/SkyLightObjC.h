#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Typed calls to the private class resolved at runtime. No SkyLight link dependency.
@protocol VDSkyLightDisplay <NSObject>
- (nullable instancetype)initWithConfiguration:(id)configuration error:(NSError **)error;
- (BOOL)applySettings:(id)settings error:(NSError **)error;
@property (nonatomic, readonly) uint32_t displayID;
- (void)destroy;
@end

FOUNDATION_EXPORT BOOL VDHasSkyLightDisplayAPI(void);
FOUNDATION_EXPORT id<VDSkyLightDisplay> _Nullable VDCreateSkyLightDisplay(
    NSObject *configuration, NSError **error
) NS_RETURNS_RETAINED;

NS_ASSUME_NONNULL_END
