#import "GeneratedPluginRegistrant.h"
#include <stdint.h>

// The iOS runtime is a static framework. This direct reference prevents
// dead-stripping and avoids relying on exported executable symbols.
struct OrtApiBase;
extern const struct OrtApiBase *OrtGetApiBase(void);
static inline uintptr_t JingshiORTBaseAddress(void) {
    return (uintptr_t)OrtGetApiBase();
}
