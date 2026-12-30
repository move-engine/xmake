module;
#include "build/value.h"
export module host;
static_assert(VALUE > 0, "bad input");
export constexpr int value = VALUE;
export int read_value() { return value; }
