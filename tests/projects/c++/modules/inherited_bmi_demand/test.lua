inherit(".test_base")
import("core.base.semver")
import("lib.detect.find_tool")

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

-- Supplying only --extra discards the toolchain, platform and scanner options.
function _enable_extra(opt)
    local argv = {"f", "--yes", "--extra=y", "--toolchain=" .. opt.toolchain}
    if opt.platform then
        table.join2(argv, {"-p", opt.platform})
    end
    local policies = "--policies=build.c++.modules.std:n,build.c++.modules.fallbackscanner:" .. (opt.fallbackscanner and "y" or "n")
    policies = policies .. ",build.c++.modules.two_phases:" .. (opt.two_phases and "y" or "n")
    if opt.precompile_reduced_bmi then
        policies = policies .. ",build.c++.modules.clang.precompile_reduced_bmi:y"
    end
    table.insert(argv, policies)
    os.execv("xmake", argv)
end

function _gcc_scanner()
    local records = os.files("build/.deps/launcher/**/B.cppm.d")
    assert(#records == 1, "expected one launcher scan for B")
    return io.load(records[1]).values[3]
end

function _build(opt)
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
    local scanner = _gcc_scanner()
    _enable_extra(opt)
    _build_and_check("launcher", "AB", "16")
    assert(_gcc_scanner() == scanner, "changed scanner when enabling EXTRA")
    print("GCC scanner after definition change: %s", scanner)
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

-- Clang and MSVC also pass transitive references from the consumer's map.
function _references(opt)
    local extension = opt.toolchain == "msvc" and ".ifc" or ".pcm"
    local function check_compile(name, flags)
        local output = os.iorun("xmake build -v " .. (flags or "") .. " launcher")
        local file = assert(os.files("build/.gens/launcher/**/" .. name .. extension)[1], output)
        for line in output:gmatch("[^\r\n]+") do
            if line:find(name .. ".cppm", 1, true) and path.unix(line):find(path.unix(file), 1, true) then
                if opt.toolchain == "msvc" then
                    assert(line:find("-ifcOutput", 1, true), line)
                else
                    local mode = opt.precompile_reduced_bmi and "--precompile-reduced-bmi" or "--precompile"
                    assert(line:find(" " .. mode .. " ", 1, true), line)
                    assert((line:find("-fmodule-output=", 1, true) == nil) == opt.two_phases, line)
                end
                return
            end
        end
        raise("no compile command produced %s\n%s", file, output)
    end
    local function outputs(target, expected)
        local names = {}
        for _, file in ipairs(os.files(path.join("build/.gens", target, "**" .. extension))) do
            table.insert(names, path.basename(file))
        end
        table.sort(names)
        assert(table.concat(names) == expected, "expected '%s' for %s, got '%s'", expected, target, table.concat(names))
    end
    _inputs()
    _main("", "0")
    os.exec("xmake -r -j4 launcher")
    outputs("launcher", "")
    assert(os.iorun("xmake run launcher"):trim() == "0")

    local output = os.iorun("xmake -rvD -j4 mixed")
    assert(output:find("<mixed>%s+reuse%s+src[/\\]A%.cppm%s+from%s+<library>"), output)
    outputs("mixed", "B")
    local reference = "B=" .. os.files("build/.gens/mixed/**/B" .. extension)[1]
    assert(path.unix(output):find(path.unix(reference), 1, true), output)
    assert(os.iorun("xmake run mixed"):trim() == "24")

    _main("import A;\n", "Selected::value + answer()")
    check_compile("A", "-r -j4")
    outputs("launcher", "AB")
    assert(os.iorun("xmake run launcher"):trim() == "4")

    -- Only B changes while A is not requested. The alias in A fixes the
    -- template argument when A is compiled, not when main reads the value.
    os.sleep(1100)
    _main("import B;\n", "base")
    _enable_extra(opt)
    check_compile("B")
    assert(os.iorun("xmake run launcher"):trim() == "12")
    os.sleep(1100)
    _main("import A;\n", "Selected::value")
    check_compile("A")
    assert(os.iorun("xmake run launcher"):trim() == "13")

    -- Clang and MSVC scans do not list the header in B's global module
    -- fragment. A forced rebuild must take effect when we next need A.
    os.sleep(1100)
    io.writefile("build/settings.h", "#define SETTING 12\n")
    _main("", "0")
    output = os.iorun("xmake build -r launcher")
    assert(not output:find("<launcher> compiling.module.", 1, true), output)
    outputs("launcher", "AB")
    assert(os.iorun("xmake run launcher"):trim() == "0")
    os.sleep(1100)
    _main("import A;\n", "Selected::value")
    check_compile("A")
    assert(os.iorun("xmake run launcher"):trim() == "23")
    output = os.iorun("xmake build launcher")
    assert(not output:find("compiling", 1, true) and not output:find("linking", 1, true), output)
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
        build_tests("msvc", {version = msvc_min_ver(), build = _references, flags = {"--extra=n"}})
    elseif is_host("linux") then
        local clang = find_tool("clang", {version = true})
        if clang and clang.version and semver.compare(clang.version, clang_min_ver()) >= 0 then
            local opt = {compiler = "clang", version = clang_min_ver(), build = _references, flags = {"--extra=n"}}
            build_tests("clang", opt)
            build_tests("clang", table.join(opt, {two_phases = false}))
            if semver.compare(clang.version, "23") >= 0 then
                build_tests("clang", table.join(opt, {precompile_reduced_bmi = true}))
            end
        end
    end
end
