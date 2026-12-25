#ifndef EBS_ATRAC_BRIDGE_H
#define EBS_ATRAC_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct EBSATRAC EBSATRAC;
// Pass the 14 RIFF format extension bytes for ATRAC3, or NULL for ATRAC3plus.
EBSATRAC *ebs_atrac_create(int32_t channels, int32_t frameBytes, const uint8_t *extra14OrNull);
// Input contains frameBytes bytes. Output has room for 2048 samples per channel.
// Returns the number of decoded samples per channel, or zero on error.
int32_t ebs_atrac_decode(EBSATRAC *decoder, const uint8_t *frame, int16_t *output);
void ebs_atrac_free(EBSATRAC *decoder);

#ifdef __cplusplus
}
#endif

#endif
