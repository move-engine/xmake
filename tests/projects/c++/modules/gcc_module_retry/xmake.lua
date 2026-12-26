set_languages("c++20")

target("provider")
    set_kind("static")
    add_files("build/a.cppm", {public = true, always_added = true})

target("app")
    set_kind("binary")
    add_deps("provider")
    add_files("build/b.cppm", {always_added = true})
    add_files("c.cppm", "other.cppm", "main.cpp")
