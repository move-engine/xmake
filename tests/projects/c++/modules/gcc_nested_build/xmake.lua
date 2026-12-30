set_languages("c++20")
set_policy("build.c++.modules.std", false)
set_policy("run.autobuild", false)
set_targetdir("build/bin")

-- A generator needs the tool before the main graph can scan its inputs.
rule("test.nested")
    set_kind("project")
    before_build(function ()
        import("actions.build.build", {rootdir = os.programdir(), alias = "build_targets"})
        import("private.action.utils", {alias = "actions"})
        local roots = actions.get_targets_and_group()
        local root = roots[1]
        local change = os.getenv("XMAKE_TEST_NESTED")
        if root == "direct" or root == "parent" then
            build_targets({"extra"})
            build_targets({root})
            if change == "add" or change == "remove" then
                os.sleep(1100)
                io.writefile("build/use.cpp", change == "add" and "import helper;\nint use() { return answer(); }\n" or "int use() { return 1; }\n")
            end
        elseif change == "retry" then
            local failure
            try
            {
                function () build_targets({"tool"}) end,
                catch
                {
                    function (errors) failure = tostring(errors) end
                }
            }
            assert(failure and failure:find("bad input", 1, true), "expected a compiler failure: %s", failure)
            os.sleep(1100)
            io.writefile("build/value.h", "#define VALUE 4\n")
        else
            build_targets({root == "game" and "tool" or root})
            if change == "edit" then
                os.sleep(1100)
                io.writefile("build/value.h", "#define VALUE 3\n")
            elseif change == "disjoint" then
                build_targets({"extra"})
            elseif change == "generate" then
                import("core.base.task")
                task.run("project", {kind = "compile_commands", outputdir = "build"})
            end
        end
        print("starting outer build")
    end)
rule_end()
add_rules("test.nested")

target("host")
    set_kind("static")
    add_files("host.cppm", {public = true})

for _, name in ipairs({"tool", "reuse"}) do
    target(name)
        set_kind("binary")
        set_policy("build.c++.modules.reuse", name == "reuse")
        add_deps("host")
        add_files("tool/*.cpp", {force = {cxxflags = {{"-include", "build/user options.h"}}}})
    target_end()
end

target("game")
    set_kind("binary")
    add_deps("tool", {inherit = false})
    add_files("build/game.c", {always_added = true})

-- Exercise a target's own object list and a flattened object dependency.
target("extra")
    set_kind("object")
    add_files("extra.cpp")

target("middle")
    set_kind("object")
    add_deps("leaf")

for _, name in ipairs({"direct", "leaf", "parent"}) do
    target(name)
        set_kind(name == "leaf" and "object" or "binary")
        if name == "parent" then
            add_deps("middle")
        else
            add_files("helper.cppm", {external = true})
            add_files("build/use.cpp", {always_added = true})
        end
        if name ~= "leaf" then
            add_files("main.cpp")
            before_link(function (target)
                import("core.project.project")
                if not target:data("test.appended") then
                    table.insert(target:objectfiles(), project.target("extra"):objectfile("extra.cpp"))
                    target:data_set("test.appended", true)
                end
            end)
        end
    target_end()
end
