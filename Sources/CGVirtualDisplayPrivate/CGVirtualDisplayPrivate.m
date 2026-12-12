#import "CGVirtualDisplayPrivate.h"

// Some systems declare the final argument as an object. Passing integer 1 to
// that selector would be an invalid object pointer, not a usable HDR mode.
BOOL VDHasHDRModeSignature(BOOL reference) {
    NSMethodSignature *mode = [CGVirtualDisplayMode instanceMethodSignatureForSelector:
        @selector(initWithWidth:height:refreshRate:transferFunction:)];
    return mode && strcmp([mode getArgumentTypeAtIndex:5], @encode(unsigned int)) == 0
        && (!reference || [CGVirtualDisplaySettings instancesRespondToSelector:@selector(setIsReference:)]);
}
