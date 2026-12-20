#pragma once
#include <CoreVideo/CoreVideo.h>
#if defined(__x86_64__)
#ifdef __cplusplus
extern "C" {
#endif
typedef struct MGCDecoder MGCDecoder;
MGCDecoder * _Nullable MGCDecoderCreate(void);
void MGCDecoderDestroy(MGCDecoder * _Nonnull decoder);
CVPixelBufferRef _Nullable MGCDecode(MGCDecoder * _Nonnull decoder, const uint8_t * _Nonnull bytes,
                                    size_t length, int * _Nonnull status) CF_RETURNS_RETAINED;
#ifdef __cplusplus
}
#endif
#endif
