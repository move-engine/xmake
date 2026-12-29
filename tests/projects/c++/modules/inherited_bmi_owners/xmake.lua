set_languages("c++23")
set_targetdir("build/bin")
set_policy("build.c++.modules.culling", true)

-- The executable reuses M, but M uses its own copy of A, not the library's BMI.
target("library")
    set_kind("static")
    set_languages("c++20")
    add_files("a.cppm", "b.cppm", {public = true})

target("middle")
    set_kind("moduleonly")
    set_languages("c++20")
    add_deps("library")
    add_files("m.cppm")
    set_policy("build.c++.modules.reuse", false)

target("no_import")
    set_kind("binary")
    set_languages("c++20")
    add_deps("middle")
    add_files("no_import.cpp")
    set_policy("build.c++.modules.reuse", true)

-- Keep foo unchanged across the std.compat controls.
target("foo")
    set_kind("static")
    add_files("foo.cpp")
    set_policy("build.c++.modules", true)

target("direct")
    set_kind("binary")
    add_deps("foo")
    add_files("build/direct.cpp")
    set_policy("build.c++.modules", true)
    set_policy("build.c++.modules.reuse", true)

target("inactive")
    set_kind("moduleonly")
    add_deps("foo")
    add_files("compat_user.cppm")
    set_policy("build.c++.modules.reuse", true)

target("indirect")
    set_kind("binary")
    add_deps("inactive")
    add_files("indirect.cpp")
    set_policy("build.c++.modules.reuse", true)
