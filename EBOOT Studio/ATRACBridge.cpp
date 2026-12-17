#include "ATRACBridge.h"
#include "ATRAC/at3_decoders.h"
#include "ATRAC/compat.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <mutex>
#include <new>

// Codec failures are reported to the editor through the return value.
void av_log(int, const char *, ...) {}

struct EBSATRAC {
    ATRAC3Context *standard = nullptr;
    ATRAC3PContext *plus = nullptr;
    int channels;
    int bytes;
    alignas(32) uint8_t buffer[2048 + AV_INPUT_BUFFER_PADDING_SIZE] = {};
    alignas(32) float planes[2][2048] = {};
};

EBSATRAC *ebs_atrac_create(int32_t channels, int32_t frameBytes, const uint8_t *extra) {
    if ((channels != 1 && channels != 2) || frameBytes < 8 || frameBytes > 2048) return nullptr;
    if (extra && frameBytes != 96 * channels && frameBytes != 152 * channels && frameBytes != 192 * channels)
        return nullptr;
    // The standalone decoders initialize shared tables on first allocation.
    static std::mutex initLock;
    std::lock_guard<std::mutex> guard(initLock);
    auto *decoder = new (std::nothrow) EBSATRAC;
    if (!decoder) return nullptr;
    decoder->channels = channels;
    decoder->bytes = frameBytes;
    if (extra) decoder->standard = atrac3_alloc(channels, &decoder->bytes, extra, 14);
    else decoder->plus = atrac3p_alloc(channels, &decoder->bytes);
    if ((!decoder->standard && !decoder->plus) || decoder->bytes != frameBytes) {
        ebs_atrac_free(decoder);
        return nullptr;
    }
    return decoder;
}

int32_t ebs_atrac_decode(EBSATRAC *decoder, const uint8_t *frame, int16_t *output) {
    if (!decoder || !frame || !output) return 0;
    // FFmpeg's bit reader needs zero-padding after the supplied frame.
    std::memcpy(decoder->buffer, frame, decoder->bytes);
    int samples = 0;
    float *planes[] = { decoder->planes[0], decoder->planes[1] };
    int used = decoder->standard
        ? atrac3_decode_frame(decoder->standard, planes, &samples, decoder->buffer, decoder->bytes)
        : atrac3p_decode_frame(decoder->plus, planes, &samples, decoder->buffer, decoder->bytes);
    if (used <= 0 || samples != (decoder->standard ? 1024 : 2048)) return 0;
    for (int i = 0; i < samples; ++i) {
        for (int ch = 0; ch < decoder->channels; ++ch) {
            const float amplitude = planes[ch][i] * 32768.0f;
            if (!std::isfinite(amplitude)) return 0;
            *output++ = static_cast<int16_t>(std::lrint(std::clamp(amplitude, -32768.0f, 32767.0f)));
        }
    }
    return samples;
}

void ebs_atrac_free(EBSATRAC *decoder) {
    if (!decoder) return;
    if (decoder->standard) atrac3_free(decoder->standard);
    if (decoder->plus) atrac3p_free(decoder->plus);
    delete decoder;
}
