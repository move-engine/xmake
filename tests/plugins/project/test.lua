import("core.base.semver")
import("core.project.config")
import("core.platform.platform")
import("core.tool.toolchain")
import("lib.detect.find_tool")
import("detect.sdks.find_dotnet")

function test_vsxmake(t)

    if not is_subhost("windows") then
        return t:skip("wrong host platform")
    end

    local projname = "testproj"
    local tempdir = os.tmpfile()
    os.mkdir(tempdir)
    os.cd(tempdir)

    -- create project
    os.vrunv("xmake", {"create", projname})
    os.cd(projname)

    -- set config
    local arch = os.getenv("platform") or "x86"
    config.set("arch", arch, {readonly = true, force = true})
    platform.load(config.plat(), arch):check()

    -- create sln & vcxproj
    local vs = config.get("vs")
    local vstype = "vsxmake" .. vs
    os.execv("xmake", {"project", "-k", vstype, "-a", arch})
    os.cd(vstype)

    -- run msbuild
    try
    {
        function ()
            local runenvs = toolchain.load("msvc"):runenvs()
            local msbuild = find_tool("msbuild", {envs = runenvs})
            os.execv(msbuild.program, {"/P:XmakeDiagnosis=true", "/P:XmakeVerbose=true"}, {envs = runenvs})
        end,
        catch
        {
            function ()
                print("--- sln file ---")
                io.cat(projname .. ".sln")
                print("--- vcx file ---")
                io.cat(projname .. "/" .. projname .. ".vcxproj")
                print("--- filter file ---")
                io.cat(projname .. "/" .. projname .. ".vcxproj.filters")
                raise("msbuild failed")
            end
        }
    }

    -- clean up
    os.cd(os.scriptdir())
    os.tryrm(tempdir)
end

function test_vsxmake_csharp(t)

    if not is_subhost("windows") then
        return t:skip("wrong host platform")
    end

    local dotnet = find_dotnet()
    if not dotnet or not dotnet.sdkver then
        return t:skip("dotnet sdk not found")
    end

    local projname = "testcsproj"
    local tempdir = os.tmpfile()
    os.mkdir(tempdir)
    os.cd(tempdir)

    -- create a C# console project using xmake create
    os.vrunv("xmake", {"create", "-l", "csharp", "-t", "console", projname})
    os.cd(projname)

    -- create sln & csproj
    local arch = os.getenv("platform") or "x64"
    local vs = config.get("vs")
    local vstype = "vsxmake" .. vs
    os.execv("xmake", {"project", "-k", vstype, "-a", arch})
    os.cd(vstype)

    -- verify a .csproj was generated (not .vcxproj)
    local csproj_path = path.join(projname, projname .. ".csproj")
    assert(os.isfile(csproj_path), "expected .csproj to be generated at " .. csproj_path)
    assert(not os.isfile(path.join(projname, projname .. ".vcxproj")),
        "unexpected .vcxproj generated for C# target")

    -- verify .sln references the .csproj with the C# project type GUID
    local sln_text = io.readfile(projname .. ".sln")
    assert(sln_text:find("FAE04EC0-301F-11D3-BF4B-00C04F79EFBC", 1, true),
        "C# project type GUID missing from .sln")
    assert(sln_text:find(projname .. ".csproj", 1, true),
        ".csproj reference missing from .sln")

    -- verify the .csproj imports Xmake.CSharp.targets and has a Compile item
    local csproj_text = io.readfile(csproj_path)
    assert(csproj_text:find("Xmake.CSharp.targets", 1, true),
        "Xmake.CSharp.targets import missing from .csproj")
    assert(csproj_text:find("<Compile Include=", 1, true),
        "<Compile> item missing from .csproj")

    -- clean up
    os.cd(os.scriptdir())
    os.tryrm(tempdir)
end

function test_compile_commands(t)
    local projname = "testproj"
    local tempdir = os.tmpfile()
    os.mkdir(tempdir)
    os.cd(tempdir)

    -- create project
    os.vrunv("xmake", {"create", projname})
    os.cd(projname)

    -- generate compile_commands
    os.vrunv("xmake", {"project", "-k", "compile_commands"})

    -- test autoupdate
    io.insert("xmake.lua", 1, 'add_rules("plugin.compile_commands.autoupdate", {outputdir = ".vscode", lsp = "clangd"})')
    os.vrun("xmake")

    -- clean up
    os.cd(os.scriptdir())
    os.tryrm(tempdir)
end

-- GCC must receive the mapper path without literal quotes in exported commands.
function test_gcc_module_mapper(t)
    local gcc = is_host("linux") and find_tool("gcc", {version = true})
    local make = find_tool("make")
    if not gcc or not gcc.version or semver.compare(gcc.version, "14") < 0 or not make then
        return t:skip("requires Linux, GCC 14 or later and Make")
    end
    local dir = os.tmpfile()
    os.mkdir(dir)
    local opt = {curdir = dir}
    io.writefile(path.join(dir, "xmake.lua"), [[
set_languages("c++20")
set_autogendir("build/module maps")
target("a")
    set_kind("static")
    add_files("a.cppm", "use.cpp")
]])
    io.writefile(path.join(dir, "a.cppm"), "export module a;\nexport constexpr int value = 42;\n")
    io.writefile(path.join(dir, "use.cpp"), "import a;\nstatic_assert(value == 42);\n")
    os.vrunv("xmake", {"f", "--toolchain=gcc", "--policies=build.c++.modules.std:n"}, opt)
    os.vrunv("xmake", {"build"}, opt)
    local bmi = assert(os.files(path.join(dir, "build/module maps/**/a.gcm"))[1])
    os.vrunv("xmake", {"project", "-k", "makefile"}, opt)
    os.rm(bmi)
    os.vrunv(make.program, {"precmds_a"}, opt)
    assert(os.isfile(bmi), "Make did not rebuild the module interface")

    -- Newer CMake versions handle modules natively, without Xmake's mapper.
    local cmake = find_tool("cmake", {version = true})
    if cmake and cmake.version and semver.compare(cmake.version, "3.28") < 0 then
        os.rm(path.join(dir, "makefile"))
        os.vrunv("xmake", {"project", "-k", "cmake"}, opt)
        os.rm(bmi)
        os.vrunv(cmake.program, {"-S", ".", "-B", "."}, opt)
        os.vrunv(cmake.program, {"--build", ".", "--target", "a"}, opt)
        assert(os.isfile(bmi), "CMake did not rebuild the module interface")
    end
    os.rm(dir)
end

function test_cmake(t)
    local cmake = find_tool("cmake")
    if not cmake then
        return t:skip("cmake not found")
    end
    local projname = "testproj"
    local tempdir = os.tmpfile()
    os.mkdir(tempdir)
    os.cd(tempdir)

    -- create project
    os.vrunv("xmake", {"create", projname})
    os.cd(projname)

    -- generate compile_commands
    os.vrunv("xmake", {"project", "-k", "cmake"})

    -- test build
    os.mkdir("build")
    os.cd("build")
    os.vrunv(cmake.program, {".."})
    os.vrunv(cmake.program, {"--build", "."})

    -- clean up
    os.cd(os.scriptdir())
    os.tryrm(tempdir)
end
