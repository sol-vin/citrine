#include "event_bus.h"
#include <stdlib.h>

static int32_t default_triple_plus_one(int32_t x) {
  return (x * 3) + 1;
}

void bus_init(EventBus *bus, int32_t channel_id) {
  if (!bus) return;
  bus->channel_id = channel_id;
  bus->on_event = NULL;
  bus->c_transform = default_triple_plus_one;
}

int32_t bus_dispatch(const EventBus *bus, int32_t code, int32_t value) {
  if (!bus || !bus->on_event) return -1;
  return bus->on_event(code + bus->channel_id, value);
}

int32_t bus_call_crystal_export(int32_t base_score, int32_t combo_mult) {
  return crystal_scale_bonus(base_score, combo_mult) + 5;
}

void bus_sort_ints(int32_t *values, uint32_t count, int32_t (*cmp_fn)(const void *, const void *)) {
  if (!values || !cmp_fn || count < 2) return;
  qsort(values, count, sizeof(int32_t), cmp_fn);
}
