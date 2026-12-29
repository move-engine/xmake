set_languages("c++20")
set_policy("build.intermediate_directory", false)
set_policy("build.c++.modules.culling", true)
set_policy("build.c++.modules.reuse", false)

target("provider")
    set_kind("static")
    set_default(false)
    add_files("build/inputs/a.cppm", {public = true, always_added = true})
    add_files("b.cppm", "c.cppm", "d.cppm", {public = true})

target("stage_exact")
    set_kind("phony")
    set_default(false)
    -- The private removal must not remove the interface request used by exact.
    remove_installfiles("build/.gens/exact/**/a.gcm")
    on_load(function (target)
        local modulehash = hash.strhash64(path.join("build", "inputs", "a.cppm"))
        local bmi = path.join("build/.gens/exact/rules/bmi/cache/interfaces", modulehash, "a.gcm")
        target:add("installfiles", path.absolute(bmi), {public = true, prefixdir = "exact"})
        if os.getenv("XMAKE_TEST_ENABLE_STAGE_EXACT") ~= "1" then
            target:set("enabled", false) -- exact still installs this dependency's public files
        end
    end)

target("exact")
    set_kind("binary")
    set_policy("build.c++.modules", true)
    add_deps("provider", "stage_exact")
    add_files("main.cpp")
    add_installfiles("build/.gens/exact/*.gcm") -- one star does not recurse
    add_headerfiles("build/.gens/exact/**/c.gcm") -- binaries do not install headerfiles

target("wild")
    set_kind("binary")
    set_policy("build.c++.modules", true)
    add_deps("provider")
    add_files("main.cpp")
    remove_installfiles("build/.gens/wild/**/d.gcm")
    on_load(function (target)
        local excluded_dir = hash.strhash64("c.cppm")
        target:add("installfiles", "build/.gens/wild/rules/bmi/cache/interfaces/(**)|" .. excluded_dir .. "|**/b.gcm", {prefixdir = "wild"})
    end)

target("headers")
    set_kind("static")
    set_policy("build.c++.modules", true)
    add_deps("provider")
    add_files("anchor.cpp")
    add_headerfiles("build/.gens/headers/**/a.gcm")
    add_headerfiles("build/.gens/headers/**/c.gcm", {install = false})
