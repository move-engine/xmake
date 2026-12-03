#include <cstdio>
#include "imports.h"
import value;
#if USE_DETAIL
import detail;
#endif

int main() {
#if USE_DETAIL
    std::printf("%d\n", value() + detail_value());
#else
    std::printf("%d\n", value());
#endif
}
