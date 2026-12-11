#include "mages_runtime.h"
#include "mages_metal_gpu.h"

#import <Foundation/Foundation.h>
#include <TargetConditionals.h>

namespace aetherkiri::mages {

void RegisterStandaloneAppleRuntime() {
    @autoreleasepool {
        NSBundle *bundle = NSBundle.mainBundle;
#if TARGET_OS_IOS
        bundle = [NSBundle bundleWithURL:[bundle.privateFrameworksURL
            URLByAppendingPathComponent:@"AetherFlutterNative.framework" isDirectory:YES]];
#endif
        if (NSString *data = [bundle pathForResource:@"mages-data" ofType:nil]) {
            SetDataDirectory(data.fileSystemRepresentation);
        }
        const auto *gpu = MetalGpuCallbacks();
        if (gpu && HasDataDirectory()) {
            RegisterGpuBridge(gpu);
            RegisterRuntimeProvider();
        }
    }
}

}  // namespace aetherkiri::mages
