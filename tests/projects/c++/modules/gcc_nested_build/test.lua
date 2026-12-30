inherit(".test_base")
import("core.base.colors")
import("core.base.json")

-- Both files match the same glob. GCC accepts two mappers for the same
-- import, so a working executable alone cannot detect a leaked argument.
function _mapper(args)
    local include = table.find_first(args, "-include")
    assert(include and path.unix(args[include + 1]) == "build/user options.h", "lost grouped include")
    local mapper
    for _, arg in ipairs(args) do
        if arg:startswith("-fmodule-mapper=") then
            assert(not mapper, "multiple mappers: %s", os.args(args))
            mapper = arg
        end
    end
    return assert(mapper, "missing mapper: %s", os.args(args))
end

function _check_commands(output)
    local actual, generated = {}, {}
    local function collect(commands, args)
        local index = table.find_first(args, "-o")
        local object = index and path.unix(args[index + 1])
        if object and object:startswith("build/.objs/tool/") and object:find(".cpp.", 1, true) then
            commands[path.filename(object)] = _mapper(args)
        end
    end
    for line in output:gmatch("[^\r\n]+") do
        if line:find(" -c ", 1, true) then
            collect(actual, os.argv(line))
        end
    end
    for _, command in ipairs(json.loadfile("build/compile_commands.json")) do
        collect(generated, command.arguments)
    end
    local previous
    for _, name in ipairs({"main.cpp", "other.cpp"}) do
        local records = os.files("build/.deps/tool/**/tool/" .. name .. ".*.d")
        assert(#records == 1, "expected one object record for %s", name)
        local object = path.basename(records[1])
        local saved = _mapper(io.load(records[1]).values[2])
        assert(saved == actual[object] and saved == generated[object], "wrong mapper for %s", name)
        assert(saved ~= previous, "glob siblings shared a mapper")
        previous = saved
    end
end

function _build()
    os.tryrm("build")
    os.mkdir("build")
    io.writefile("build/value.h", "#define VALUE 1\n")
    io.writefile("build/user options.h", "#define OFFSET 10\n")
    io.writefile("build/game.c", "int main(void) { return 0; }\n")
    io.writefile("build/use.cpp", "int use() { return 1; }\n")

    local function build(target, jobs, change)
        local output, errors = os.iorunv(os.programfile(), {"build", "-j" .. jobs, "-v", target},
                                         {envs = {XMAKE_TEST_NESTED = change or "none"}})
        output = colors.ignore(output .. (errors or ""))
        local first, last = output:find("starting outer build", 1, true)
        assert(first, "missing nested build\n%s", output)
        return output:sub(1, first - 1), output:sub(last + 1)
    end
    local function idle(output)
        for _, action in ipairs({"scanning.module.deps", "compiling.", "archiving.", "linking."}) do
            assert(not output:find(action, 1, true), "unexpected %s\n%s", action, output)
        end
    end
    local function warm(target, jobs, change)
        local before, after = build(target, jobs, change)
        idle(before)
        idle(after)
    end
    local function check(target, expected)
        local mingw = is_subhost("windows") or is_subhost("msys")
        local binary = path.join("build", "bin", target .. (mingw and ".exe" or ""))
        assert(os.iorunv(binary, {}):trim() == expected, "stale %s", target)
    end
    local function check_tool(output)
        for pattern, expected in pairs({["compiling%.module%."] = 2, ["archiving%."] = 1, ["<tool> linking%."] = 1}) do
            local _, count = output:gsub(pattern, "")
            assert(count == expected, "wrong count of %s\n%s", pattern, output)
        end
    end

    local before, after = build("game", 2)
    check_tool(before)
    assert(not after:find("<host>", 1, true) and not after:find("<tool>", 1, true), "repeated host work\n%s", after)
    check("tool", "22")
    warm("game", 1)
    build("extra", 1)
    warm("game", 2, "disjoint")
    warm("game", 2, "generate")
    _check_commands(before)

    -- A previously current archive must be rebuilt if its header changes
    -- before the outer prepare. Both the library and its importers must agree.
    before, after = build("game", 2, "edit")
    idle(before)
    check_tool(after)
    check("tool", "26")
    warm("game", 1)
    local scans = os.files("build/.deps/**/host.cppm.d")
    local importers = os.files("build/.deps/tool/**/tool/*.cpp.d")
    table.join2(scans, importers)
    assert(#scans == 4, "expected host and tool scan records")
    for _, file in ipairs(scans) do
        assert(not io.readfile(file):find("-fmodule-mapper=", 1, true), "mapper leaked into %s", file)
    end

    os.sleep(1100) -- allow for filesystems with coarse timestamps
    io.writefile("build/value.h", "#define VALUE 0\n")
    build("game", 1, "retry")
    check("tool", "28")
    warm("game", 2)
    before, after = build("reuse", 1)
    idle(after)
    assert(#os.files("build/.gens/reuse/**/host.gcm") == 0, "expected reuse of the host BMI")
    check("reuse", "28")
    warm("reuse", 2)

    io.writefile("build/game.c", "int main(void) { return 1; }\n")
    before, after = build("game", 2)
    idle(before)
    assert(after:find("linking.", 1, true), "missed game relink\n%s", after)
    warm("game", 1)

    -- Adding an import admits the module object; removing it drops that
    -- object from the link without losing the rule-appended extra object.
    for _, target in ipairs({"direct", "parent"}) do
        for _, change in ipairs({"add", "remove"}) do
            build(target, 2, change)
            check(target, change == "add" and "52" or "11")
            local files = os.files("build/.deps/" .. target .. "/**/" .. target .. "*.d")
            assert(#files == 1 and (io.readfile(files[1]):find("helper.cppm.", 1, true) ~= nil) == (change == "add"),
                   "wrong link inputs for %s after %s", target, change)
            warm(target, 1)
        end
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
