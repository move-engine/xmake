inherit(".test_base")

function _build()
    os.mkdir("build")
    io.writefile("build/config.h", '#include "module settings.h"\n')
    io.writefile("build/module settings.h", "#define CONFIG_VALUE 1\n")
    io.writefile("build/imports.h", "#define USE_DETAIL 0\n")
    os.exec("xmake")
    assert(os.iorun("xmake run header_deps"):trim() == "1")

    local function edit_and_check(header, contents, expected)
        os.sleep(1100) -- file modification times have one-second resolution
        io.writefile(path.join("build", header), contents .. "\n")
        os.exec("xmake")
        assert(os.iorun("xmake run header_deps"):trim() == expected)
    end
    -- Change a module's implementation, then add and remove an import.
    edit_and_check("module settings.h", "#define CONFIG_VALUE 3", "3")
    edit_and_check("module settings.h", "#define CONFIG_VALUE 2", "2")
    edit_and_check("module settings.h", "#define CONFIG_VALUE 1", "1")
    -- Only the ordinary translation unit now needs a different module mapper.
    edit_and_check("imports.h", "#define USE_DETAIL 1", "3")

    local output = os.iorun("xmake")
    for _, action in ipairs({"scanning.module.deps", "compiling", "linking"}) do
        assert(not output:find(action, 1, true), "unchanged build repeated " .. action)
    end
end

function main()
    local opt = {compiler = "gcc", version = gcc_min_ver(), build = _build}
    if is_subhost("windows") or is_subhost("msys") then
        opt.platform = "mingw"
    end
    if is_host("linux") or opt.platform then
        build_tests("gcc", opt)
        opt.fallbackscanner = true
        build_tests("gcc", opt)
    end
end
