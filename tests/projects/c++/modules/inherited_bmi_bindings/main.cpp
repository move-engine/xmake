#include <cstdio>

extern "C" int app_value();

int main() {
    std::printf("%d\n", app_value());
}
