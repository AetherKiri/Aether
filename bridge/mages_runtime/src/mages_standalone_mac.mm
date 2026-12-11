#include "mages_runtime.h"
#include "mages_metal_gpu.h"

#import <Foundation/Foundation.h>

namespace aetherkiri::mages {

void RegisterStandaloneMacRuntime() {
    @autoreleasepool {
        if (NSString *data = [NSBundle.mainBundle pathForResource:@"mages-data" ofType:nil]) {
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
