inherit(".test_base")

function _build()
    os.mkdir("build")
    io.writefile("build/config.h", "#include \"settings.h\"\n")
    io.writefile("build/settings.h", "#define CONFIG_VALUE 1\n")
    os.exec("xmake")
    assert(os.iorun("xmake run header_deps"):trim() == "1")

    os.sleep(1100) -- file modification times have one-second resolution
    io.writefile("build/settings.h", "#define CONFIG_VALUE 2\n")
    os.exec("xmake")
    assert(os.iorun("xmake run header_deps"):trim() == "2", "module did not pick up the edited header")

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
