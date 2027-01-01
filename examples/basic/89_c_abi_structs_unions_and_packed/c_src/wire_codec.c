#include "wire_codec.h"
#include <string.h>

uint32_t wire_inspect_packed(const WireHeader *hdr, int32_t *out_bias) {
  if (!hdr) return 0;
  if (out_bias) *out_bias = (int32_t)hdr->bias;
  return ((uint32_t)hdr->magic << 24) ^ ((uint32_t)hdr->seq << 8) ^ hdr->payload_crc;
}

int32_t wire_populate_frame(PacketFrame *frame, uint16_t seq) {
  if (!frame) return 0;
  frame->hdr.magic = 0xA5;
  frame->hdr.seq = seq;
  frame->hdr.payload_crc = 0x12345678u;
  frame->hdr.bias = -321;
  memcpy(frame->tag, "VAG2", 5);
  frame->lanes[0] = 100;
  frame->lanes[1] = 200;
  frame->lanes[2] = 300;
  frame->lanes[3] = 400;
  return (int32_t)sizeof(PacketFrame);
}

int32_t wire_sum_vec3_array(const Vec3i *pts, int32_t count) {
  int32_t acc = 0;
  for (int32_t i = 0; i < count; ++i) {
    acc += pts[i].x + pts[i].y + pts[i].z;
  }
  return acc;
}
