#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct Vec3i {
  int32_t x;
  int32_t y;
  int32_t z;
} Vec3i;

typedef struct __attribute__((packed)) WireHeader {
  uint8_t magic;
  uint16_t seq;
  uint32_t payload_crc;
  int16_t bias;
} WireHeader;

typedef union FloatBits {
  float f;
  uint32_t u;
  uint8_t bytes[4];
} FloatBits;

typedef struct PacketFrame {
  WireHeader hdr;
  uint8_t tag[5];
  int32_t lanes[4];
} PacketFrame;

uint32_t wire_inspect_packed(const WireHeader *hdr, int32_t *out_bias);
int32_t wire_populate_frame(PacketFrame *frame, uint16_t seq);
int32_t wire_sum_vec3_array(const Vec3i *pts, int32_t count);

#ifdef __cplusplus
}
#endif
