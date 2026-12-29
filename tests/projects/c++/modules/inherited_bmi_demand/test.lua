inherit(".test_base")

function _main(imports, expression)
    io.writefile("build/main.cpp", imports .. [[
#include <stdio.h>
int main() { printf("%d\n", ]] .. expression .. "); }\n")
end

-- Only the consumer compiles with -fmodule-only. A missing output or a
-- forced rebuild distinguishes a skipped job from a successful cache hit.
function _build_and_check(target, expected, result, flags)
    local output = os.iorun("xmake -v " .. (flags or "") .. " " .. target)
    local produced = {}
    for line in output:gmatch("[^\r\n]+") do
        if line:find("-fmodule-only", 1, true) and line:find(" -c ", 1, true) then
            local name = assert(line:match("([ABCD])%.cppm"), line)
            table.insert(produced, name)
        end
    end
    table.sort(produced)
    assert(table.concat(produced) == expected, "expected BMI-only commands for '%s', got '%s'\n%s", expected, table.concat(produced), output)
    assert(os.iorun("xmake run " .. target):trim() == result)
end

function _inputs()
    os.mkdir("build")
    io.writefile("build/settings.h", "#define SETTING 2\n")
    io.writefile("build/impl.cpp", "module A;\nint answer() { return 1; }\n")
    io.writefile("build/mixed.cpp", "import A;\nimport C;\n#include <stdio.h>\nint main() { printf(\"%d\\n\", value.number + other); }\n")
end

function _build()
    _inputs()
    _main("", "0")
    _build_and_check("launcher", "", "0", "-r -j1")
    _build_and_check("keep", "AB", "0")
    _build_and_check("unculled", "ABCD", "0")
    os.tryrm("build/install")
    os.exec("xmake install -o build/install library")
    for _, name in ipairs({"A", "B", "C", "D"}) do
        assert(#os.files("build/install/modules/**/" .. name .. ".cppm") == 1)
        assert(#os.files("build/install/modules/**/" .. name .. ".cppm.meta-info") == 1)
    end

    _main("import A;\n", "value.number + answer()")
    _build_and_check("launcher", "AB", "4", "-r -j4")
    local output = os.iorun("xmake build launcher")
    for _, action in ipairs({"scanning.module.deps", "compiling", "archiving", "linking"}) do
        assert(not output:find(action, 1, true), output)
    end
    os.sleep(1100) -- source mtimes have one-second resolution
    io.writefile("build/impl.cpp", "module A;\nint answer() { return 2; }\n")
    _build_and_check("launcher", "", "5")
    os.sleep(1100)
    io.writefile("build/settings.h", "#define SETTING 3\n")
    _build_and_check("launcher", "AB", "6")
    os.exec("xmake f --extra=y")
    _build_and_check("launcher", "AB", "16")
    _build_and_check("launcher", "AB", "16", "-r")

    -- A module can be needed even if the source refers to none of its names.
    os.rm("build/.gens/launcher/**.gcm")
    _main("import C;\n", "0")
    _build_and_check("launcher", "CD", "0", "-r")
    -- The other root imports A and C from the library. GCC must use A's
    -- own B, not build the local B that strict flag checking made available.
    for _, roots in ipairs({"launcher mixed", "mixed launcher"}) do
        local output = os.iorun("xmake -rvD -j4 " .. roots)
        assert(output:find("<mixed>%s+reuse%s+src[/\\]A%.cppm%s+from%s+<library>"), output)
        assert(not output:find("<mixed>%s+reuse%s+src[/\\]B%.cppm"), output)
        assert(#os.files("build/.gens/mixed/**.gcm") == 0, output)
        assert(#os.files("build/.gens/launcher/**.gcm") == 2, output)
        assert(os.iorun("xmake run mixed"):trim() == "35")
    end
    _main("import A;\nimport C;\n", "value.number + other")
    _build_and_check("launcher", "ABCD", "35", "-r")
    os.sleep(1100)
    _main("", "0")
    os.rm("build/.gens/launcher/**.gcm")
    _build_and_check("launcher", "", "0")
    os.sleep(1100)
    _main("import A;\n", "value.number")
    _build_and_check("launcher", "AB", "14")
end

function _msvc()
    _inputs()
    _main("import A;\n", "value.number + answer()")
    os.exec("xmake -r -j4 launcher")
    for _, name in ipairs({"A", "B", "C", "D"}) do
        local expected = (name == "A" or name == "B") and 1 or 0
        assert(#os.files("build/.gens/launcher/**/" .. name .. ".ifc") == expected, "unexpected MSVC output for %s", name)
    end
    assert(os.iorun("xmake run launcher"):trim() == "4")
end

function main(_)
    local opt = {compiler = "gcc", version = gcc_min_ver(), build = _build, flags = {"--extra=n"}}
    if is_subhost("windows") or is_subhost("msys") then
        opt.platform = "mingw"
    end
    if is_host("linux") or opt.platform then
        build_tests("gcc", opt)
        opt.fallbackscanner = true
        build_tests("gcc", opt)
    end
    if is_subhost("windows") then
        build_tests("msvc", {version = msvc_min_ver(), build = _msvc, flags = {"--extra=n"}})
    end
end
