// Debian 13's swiftlang 6.0.3 ships a libswiftObservation that calls
// swift::threading::fatal, which none of its libraries defines, so nothing that
// uses Observation links. This is that function, under its C++ name.
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>

void _ZN5swift9threading5fatalEPKcz(const char *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    vfprintf(stderr, format, arguments);
    va_end(arguments);
    abort();
}
