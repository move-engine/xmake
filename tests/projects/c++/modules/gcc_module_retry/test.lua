inherit(".test_base")

function _write_provider(value)
    io.writefile("build/a.cppm", "export module a;\nexport constexpr int a_value = " .. value .. ";\n")
end

function _output(pattern)
    local files = os.files(pattern)
    assert(#files == 1, "expected one output for %s, got %d", pattern, #files)
    return files[1]
end

function _build(opt)
    os.mkdir("build")
    os.tryrm("build/fail.h")
    _write_provider(1)
    io.writefile("build/b.cppm", [[
export module b;
import a;
#if __has_include("fail.h")
static_assert(false, "importer failure");
#endif
export constexpr int b_value = a_value + 10;
]])
    os.exec("xmake -j1 app")
    assert(os.iorun("xmake run app"):trim() == "1111")

    -- Require a single shared provider, not a private BMI built by app.
    local a = _output("build/.gens/**/a.gcm")
    local b = _output("build/.gens/**/b.gcm")
    local c = _output("build/.gens/**/c.gcm")
    local other = _output("build/.gens/**/other.gcm")
    local other_mtime = os.mtime(other)
    local function retry(expected)
        local provider_mtime = os.mtime(a)
        os.exec("xmake -j1 app")
        assert(os.iorun("xmake run app"):trim() == expected)
        assert(os.mtime(a) == provider_mtime, "rebuilt the current provider")
        assert(os.mtime(other) == other_mtime, "rebuilt an unrelated module")
        local output = os.iorun("xmake -j1 app")
        for _, action in ipairs({"scanning.module.deps", "compiling", "archiving", "linking"}) do
            assert(not output:find(action, 1, true), "unchanged build repeated " .. action)
        end
    end

    -- Stop after replacing A, before the generated importer B or its consumer C runs.
    local a_time, b_time, c_time = os.mtime(a), os.mtime(b), os.mtime(c)
    os.sleep(1100)
    _write_provider(2)
    os.exec("xmake -j1 provider")
    assert(os.mtime(a) > a_time and os.mtime(b) == b_time and os.mtime(c) == c_time)
    retry("1112")
    assert(os.mtime(b) > b_time and os.mtime(c) > c_time)

    -- A failed compile normally removes outputs. Restore only the old artifacts
    -- to model interruption before cleanup, leaving Xmake's dependency state alone.
    local object_suffix = opt.platform == "mingw" and ".obj" or ".o"
    local object = _output("build/.objs/app/**/b.cppm" .. object_suffix)
    os.cp(b, "build/old.gcm")
    os.cp(object, "build/old.o")
    os.sleep(1100)
    _write_provider(3)
    io.writefile("build/fail.h", "")
    local failure
    try
    {
        function ()
            os.run("xmake -j1 app")
        end,
        catch
        {
            function (errors)
                failure = tostring(errors)
            end
        }
    }
    os.rm("build/fail.h")
    assert(failure and failure:find("importer failure", 1, true), "expected B to fail: %s", failure)
    os.mv("build/old.gcm", b)
    os.mv("build/old.o", object)
    retry("1113")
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
