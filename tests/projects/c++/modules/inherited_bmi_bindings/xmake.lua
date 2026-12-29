set_languages("c++20")
set_policy("run.autobuild", false)
set_policy("build.c++.modules", true)
set_policy("build.c++.modules.culling", true)

target("provider")
    set_kind("static")
    add_files("build/slot1.cppm", "build/slot2.cppm", "build/left.cppm", "build/right.cppm",
              {public = true, always_added = true})

target("app")
    set_kind("binary")
    set_policy("build.c++.modules.reuse", os.getenv("XMAKE_TEST_INHERITED_BMI_REUSE") == "1")
    add_deps("provider")
    add_files("implementation.mpp", "main.cpp")

target("unrelated")
    set_kind("static")
    add_files("unrelated.cppm")
