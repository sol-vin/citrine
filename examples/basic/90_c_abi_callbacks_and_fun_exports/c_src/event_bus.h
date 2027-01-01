#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef int32_t (*EventHandlerFn)(int32_t code, int32_t value);
typedef int32_t (*TransformFn)(int32_t x);

typedef struct EventBus {
  int32_t channel_id;
  EventHandlerFn on_event;
  TransformFn c_transform;
} EventBus;

// Top-level Crystal `fun` exported to C:
extern int32_t crystal_scale_bonus(int32_t base_score, int32_t combo_mult);

void bus_init(EventBus *bus, int32_t channel_id);
int32_t bus_dispatch(const EventBus *bus, int32_t code, int32_t value);
int32_t bus_call_crystal_export(int32_t base_score, int32_t combo_mult);
void bus_sort_ints(int32_t *values, uint32_t count, int32_t (*cmp_fn)(const void *, const void *));

#ifdef __cplusplus
}
#endif
