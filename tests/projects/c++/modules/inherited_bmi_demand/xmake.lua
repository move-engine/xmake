set_languages("c++20")
set_policy("run.autobuild", false)
set_policy("build.c++.modules", true)
set_policy("build.c++.modules.reuse", false)

option("extra")
    set_default(false)

target("library")
    set_kind("static")
    add_files("src/A.cppm", "src/C.cppm", "src/D.cppm", {public = true})
    add_files("src/B.cppm", {public = true, defines = has_config("extra") and "EXTRA=10" or "EXTRA=0"})
    add_files("build/impl.cpp", {always_added = true})
    add_includedirs("build", {public = true})

for _, name in ipairs({"launcher", "keep", "unculled"}) do
    target(name)
        set_kind("binary")
        add_deps("library")
        add_files("build/main.cpp", {always_added = true})
        if name == "keep" then
            on_config(function (target)
                target:fileconfig_add(path.join("src", "A.cppm"), {cull = false})
            end)
        elseif name == "unculled" then
            set_policy("build.c++.modules.culling", false)
        end
end

-- Strict checking permits reuse of A, but not B with its per-file definition.
target("mixed")
    set_kind("binary")
    set_policy("build.c++.modules.reuse", true)
    set_policy("build.c++.modules.reuse.strict", true)
    add_deps("library")
    add_files("build/mixed.cpp", {always_added = true})
