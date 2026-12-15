// C declarations Swift needs with exact C layout / private symbols.
#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>

// MARK: - AppleSMC user client (read-only use: no root needed)

typedef struct { uint8_t major, minor, build, reserved; uint16_t release; } SMCVers;
typedef struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } SMCPLimit;
typedef struct { uint32_t dataSize; uint32_t dataType; uint8_t dataAttributes; } SMCKeyInfo;
typedef struct {
    uint32_t key;
    SMCVers vers;
    SMCPLimit pLimitData;
    SMCKeyInfo keyInfo;
    uint8_t result, status, data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCParam; // 80 bytes, same as the kernel's SMCKeyData_t

// MARK: - IOReport (libIOReport.dylib, private; used by powermetrics/macmon, no root)

typedef struct IOReportSubscription *IOReportSubscriptionRef;
CFDictionaryRef IOReportCopyChannelsInGroup(CFStringRef group, CFStringRef subgroup, uint64_t a, uint64_t b, uint64_t c) CF_RETURNS_RETAINED;
IOReportSubscriptionRef IOReportCreateSubscription(void *a, CFMutableDictionaryRef desired, CFMutableDictionaryRef *subbed, uint64_t channelID, CFTypeRef b);
CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef sub, CFMutableDictionaryRef subbed, CFTypeRef a) CF_RETURNS_RETAINED;
CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef prev, CFDictionaryRef cur, CFTypeRef a) CF_RETURNS_RETAINED;
CFStringRef IOReportChannelGetChannelName(CFDictionaryRef ch) CF_RETURNS_NOT_RETAINED;
CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef ch) CF_RETURNS_NOT_RETAINED;
int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef ch, int32_t idx);
