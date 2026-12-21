#import "CPUDecoder.h"
#import <Foundation/Foundation.h>
#include <cstring>
#include <new>
extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/log.h>
}

// Only the native CPU decoder is built. Keep the reference frames in the
// codec and hand the display its own complete, independently retained NV12.
struct MGCDecoder {
    AVCodecContext *codec = nullptr;
    AVPacket *packet = nullptr;
    AVFrame *frame = nullptr;
    CVPixelBufferPoolRef pool = nullptr;
    int width = 0, height = 0;
    bool fullRange = false;
    bool needsKeyframe = true;

    void recover() {
        if (!needsKeyframe) avcodec_flush_buffers(codec);
        needsKeyframe = true;
    }

    ~MGCDecoder() {
        avcodec_free_context(&codec);
        av_packet_free(&packet);
        av_frame_free(&frame);
        if (pool) CVPixelBufferPoolRelease(pool);
    }

    CVPixelBufferRef takeBuffer(int w, int h, bool full) {
        if (!pool || width != w || height != h || fullRange != full) {
            NSDictionary *settings = @{
                (id)kCVPixelBufferWidthKey: @(w),
                (id)kCVPixelBufferHeightKey: @(h),
                (id)kCVPixelBufferPixelFormatTypeKey: @(full ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                (id)kCVPixelBufferBytesPerRowAlignmentKey: @64
            };
            CVPixelBufferPoolRef next = nullptr;
            if (CVPixelBufferPoolCreate(nullptr, nullptr, (__bridge CFDictionaryRef)settings, &next) != kCVReturnSuccess)
                return nullptr;
            if (pool) CVPixelBufferPoolRelease(pool);
            width = w;
            height = h;
            fullRange = full;
            pool = next;
        }
        CVPixelBufferRef image = nullptr;
        NSDictionary *limit = @{(id)kCVPixelBufferPoolAllocationThresholdKey: @8};
        CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nullptr, pool, (__bridge CFDictionaryRef)limit, &image);
        return image;
    }
};

MGCDecoder *MGCDecoderCreate(void) {
    const AVCodec *h264 = avcodec_find_decoder(AV_CODEC_ID_H264);
    if (!h264) return nullptr;
    auto decoder = new(std::nothrow) MGCDecoder;
    if (!decoder) return nullptr;
    decoder->codec = avcodec_alloc_context3(h264);
    decoder->frame = av_frame_alloc();
    decoder->packet = av_packet_alloc();
    if (!decoder->codec || !decoder->frame || !decoder->packet) {
        delete decoder;
        return nullptr;
    }
    auto codec = decoder->codec;
    codec->thread_count = 3;
    // Slice threading avoids the extra full-frame delay of frame threading.
    codec->thread_type = FF_THREAD_SLICE;
    codec->flags |= AV_CODEC_FLAG_LOW_DELAY;
    codec->max_pixels = 4096 * 4096;
    codec->log_level_offset = AV_LOG_MAX_OFFSET;
    if (avcodec_open2(codec, h264, nullptr) < 0) {
        delete decoder;
        return nullptr;
    }
    return decoder;
}

void MGCDecoderDestroy(MGCDecoder *decoder) { delete decoder; }

// Invoked only when starting a stream or after an incomplete picture.
// Parameter sets can precede the first IDR slice in the same access unit.
static bool hasRandomAccess(const uint8_t *bytes, size_t count) {
    for (size_t i = 0; i + 3 < count; ++i) {
        if (bytes[i] || bytes[i+1] || bytes[i+2] != 1) continue;
        const auto type = bytes[i+3] & 0x1f;
        if (type == 5) return true;
        if (type == 1) return false;
        i += 2;
    }
    return false;
}

CVPixelBufferRef MGCDecode(MGCDecoder *decoder, const uint8_t *bytes, size_t length, int *status) {
    *status = AVERROR_INVALIDDATA;
    if (length < 4 || length > 16 * 1024 * 1024 || bytes[0] != 0) {
        decoder->recover();
        return nullptr;
    }
    if (decoder->needsKeyframe && !hasRandomAccess(bytes, length)) return nullptr;
    auto packet = decoder->packet;
    auto buffer = decoder->frame;
    av_frame_unref(buffer);
    // av_new_packet also provides libavcodec's required zero padding.
    if (av_new_packet(packet, (int)length) < 0) return nullptr;
    std::memcpy(packet->data, bytes, length);
    *status = avcodec_send_packet(decoder->codec, packet);
    av_packet_unref(packet);
    if (*status < 0) {
        if (*status != AVERROR(EAGAIN)) decoder->recover();
        return nullptr;
    }
    decoder->needsKeyframe = false;
    *status = avcodec_receive_frame(decoder->codec, buffer);
    if (*status < 0) {
        if (*status != AVERROR(EAGAIN)) decoder->recover();
        return nullptr;
    }
    const int w = buffer->width, h = buffer->height;
    const auto planes = buffer->data;
    if ((buffer->flags & AV_FRAME_FLAG_CORRUPT) || buffer->decode_error_flags != 0 ||
        (buffer->format != AV_PIX_FMT_YUV420P && buffer->format != AV_PIX_FMT_YUVJ420P) ||
        w < 2 || h < 2 || ((w | h) & 1) || w > 4096 || h > 4096 ||
        !planes[0] || !planes[1] || !planes[2] || buffer->linesize[0] < w ||
        buffer->linesize[1] < w / 2 || buffer->linesize[2] < w / 2) {
        *status = AVERROR_INVALIDDATA;
        decoder->recover();
        return nullptr;
    }
    bool full = buffer->format == AV_PIX_FMT_YUVJ420P || buffer->color_range == AVCOL_RANGE_JPEG;
    CVPixelBufferRef image = decoder->takeBuffer(w, h, full);
    if (!image) return nullptr;
    if (CVPixelBufferLockBaseAddress(image, 0) != kCVReturnSuccess) {
        CVPixelBufferRelease(image);
        return nullptr;
    }
    auto y = static_cast<uint8_t *>(CVPixelBufferGetBaseAddressOfPlane(image, 0));
    auto uv = static_cast<uint8_t *>(CVPixelBufferGetBaseAddressOfPlane(image, 1));
    const auto lumaStride = CVPixelBufferGetBytesPerRowOfPlane(image, 0);
    const auto chromaStride = CVPixelBufferGetBytesPerRowOfPlane(image, 1);
    if (!y || !uv || lumaStride < (size_t)w || chromaStride < (size_t)w) {
        CVPixelBufferUnlockBaseAddress(image, 0);
        CVPixelBufferRelease(image);
        return nullptr;
    }
    for (int row = 0; row < h; ++row)
        std::memcpy(y + row * lumaStride, planes[0] + row * buffer->linesize[0], w);
    for (int row = 0; row < h / 2; ++row) {
        auto dst = uv + row * chromaStride;
        const auto u = planes[1] + row * buffer->linesize[1];
        const auto v = planes[2] + row * buffer->linesize[2];
        #pragma clang loop vectorize(enable)
        for (int col = 0; col < w / 2; ++col) {
            dst[2 * col] = u[col];
            dst[2 * col + 1] = v[col];
        }
    }
    CVPixelBufferUnlockBaseAddress(image, 0);
    auto matrix = buffer->colorspace == AVCOL_SPC_BT470BG || buffer->colorspace == AVCOL_SPC_SMPTE170M
        ? kCVImageBufferYCbCrMatrix_ITU_R_601_4 : kCVImageBufferYCbCrMatrix_ITU_R_709_2;
    CVBufferSetAttachment(image, kCVImageBufferYCbCrMatrixKey, matrix,
                          kCVAttachmentMode_ShouldPropagate);
    return image;
}
