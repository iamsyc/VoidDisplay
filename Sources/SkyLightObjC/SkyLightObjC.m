#import "SkyLightObjC.h"
#import <objc/runtime.h>

BOOL VDHasSkyLightDisplayAPI(void) {
    Class type = NSClassFromString(@"SLVirtualDisplay");
    if (!type) return NO;
    SEL selectors[] = {
        @selector(initWithConfiguration:error:), @selector(applySettings:error:), @selector(displayID), @selector(destroy)
    };
    for (size_t i = 0; i < sizeof(selectors) / sizeof(SEL); ++i) {
        SEL selector = selectors[i];
        Method method = class_getInstanceMethod(type, selector);
        struct objc_method_description expected = protocol_getMethodDescription(@protocol(VDSkyLightDisplay), selector, YES, YES);
        if (!method || !expected.types || strcmp(method_getTypeEncoding(method), expected.types) != 0) return NO;
    }
    return YES;
}

id<VDSkyLightDisplay> VDCreateSkyLightDisplay(NSObject *configuration, NSError **error) {
    id<VDSkyLightDisplay> display = [NSClassFromString(@"SLVirtualDisplay") alloc];
    return [display initWithConfiguration:configuration error:error];
}
