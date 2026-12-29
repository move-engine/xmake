export module compat_user;
import std.compat;

export int compat_value() { return static_cast<int>(::strlen("xmake")); }
