import(".test_base", {alias = "test_build"})
import("core.base.colors")
import("core.base.json")
import("core.base.semver")
import("lib.detect.find_tool")

local mingw = is_subhost("windows") or is_subhost("msys")
local platform = mingw and "mingw" or nil
local object_suffix = mingw and ".obj" or ".o"

function _binary(target)
    return path.join("build", "bin", target .. (mingw and ".exe" or ""))
end

function _build_target(target)
    local output, errors = os.iorunv(os.programfile(), {"build", "-j1", "-vD", target})
    return colors.ignore(output .. (errors or ""))
end

function _only(pattern)
    local files = os.files(pattern)
    assert(#files == 1, "expected one %s, found %d", pattern, #files)
    return path.absolute(files[1])
end

function _absent(pattern)
    local files = os.files(pattern)
    assert(#files == 0, "unexpected output for %s: %s", pattern, table.concat(files, ", "))
end

function _reuses(output, target, source, owner)
    local pattern = "^<" .. target .. ">%s+reuse%s+(.-)%s+from%s+<" .. owner .. ">%s*$"
    for line in output:gmatch("[^\r\n]+") do
        local file = line:match(pattern)
        if file and path.absolute(file) == path.absolute(source) then
            return
        end
    end
    raise("expected %s to reuse %s from %s\n%s", target, source, owner, output)
end

-- Read the mapper file passed to the owner's real GCC compile command.
function _mapped_to(output, target, source, module, bmi)
    local flag = "-fmodule-mapper="
    local objectdir = path.join("build", ".objs", target) .. path.sep()
    for line in output:gmatch("[^\r\n]+") do
        if line:find(flag, 1, true) and line:find(objectdir, 1, true) and line:find(path.translate(source), 1, true) then
            local mapperfile, compiles_source
            for _, arg in ipairs(os.argv(line)) do
                if arg:startswith(flag) then
                    mapperfile = arg:sub(#flag + 1)
                elseif path.absolute(arg) == path.absolute(source) then
                    compiles_source = true
                end
            end
            if mapperfile and compiles_source then
                local mapper = io.readfile(mapperfile)
                for mapping in mapper:gmatch("[^\r\n]+") do
                    if path.unix(mapping) == module .. " " .. path.unix(bmi) then
                        return
                    end
                end
                raise("expected %s in %s to map to %s\n%s", module, mapperfile, bmi, mapper)
            end
        end
    end
    raise("no GCC compile command with a mapper for %s\n%s", source, output)
end

function _links(output, target, object)
    local binary = _binary(target)
    for line in output:gmatch("[^\r\n]+") do
        if line:find("-o ", 1, true) and line:find(binary, 1, true) then
            local args = os.argv(line)
            for i, arg in ipairs(args) do
                if arg == "-o" and args[i + 1] and path.absolute(args[i + 1]) == path.absolute(binary) then
                    for _, input in ipairs(args) do
                        if path.absolute(input) == object then
                            return
                        end
                    end
                    raise("expected %s in the link command for %s\n%s", object, target, line)
                end
            end
        end
    end
    raise("no link command for %s\n%s", target, output)
end

function _fresh()
    os.tryrm("build")
    os.mkdir("build")
    io.writefile("build/direct.cpp", [[
int foo_value();
int main() { return foo_value() == 5 ? 0 : 1; }
]])
end

function _build_activation()
    _build_target("middle")
    _only("build/.gens/library/**/owner_a.gcm")
    _only("build/.gens/library/**/owner_b.gcm")
    _absent("build/.gens/middle/**/*.gcm")
    _absent("build/.objs/middle/**/*" .. object_suffix)

    -- No C++ import triggers this. The executable calls M through C linkage.
    local output = _build_target("no_import")
    _reuses(output, "no_import", "m.cppm", "middle")
    _reuses(output, "no_import", "a.cppm", "library")
    local a = _only("build/.gens/middle/**/owner_a.gcm")
    local b = _only("build/.gens/middle/**/owner_b.gcm")
    _only("build/.gens/middle/**/owner_m.gcm")
    _mapped_to(output, "middle", "m.cppm", "owner_a", a)
    _mapped_to(output, "middle", "a.cppm", "owner_b", b)
    _links(output, "no_import", _only("build/.objs/middle/**/m.cppm" .. object_suffix))
    _absent("build/.gens/no_import/**/*.gcm")
    os.execv(path.absolute(_binary("no_import")), {})
end

function _compat_source(program)
    local manifest = os.iorunv(program, {"-print-file-name=libstdc++.modules.json"}):trim()
    if not os.isfile(manifest) then
        local library = os.iorunv(program, {"-print-file-name=libstdc++" .. (mingw and ".dll" or ".so")}):trim()
        manifest = path.join(path.directory(library), "libstdc++.modules.json")
    end
    if os.isfile(manifest) then
        local data = json.loadfile(manifest)
        for _, entry in ipairs(data and data.modules or {}) do
            if entry["logical-name"] == "std.compat" then
                local source = path.normalize(path.absolute(entry["source-path"], path.directory(manifest)))
                if os.isfile(source) then
                    return source
                end
            end
        end
    end
end

function _build_std_compat(source)
    local bmi_pattern = "build/.gens/**/std.compat.gcm"
    local obj_pattern = "build/.objs/**/" .. path.filename(source) .. object_suffix
    local function no_compat()
        _absent(bmi_pattern)
        _absent(obj_pattern)
    end
    local function archive()
        return os.iorunv("ar", {"t", "build/bin/libfoo.a"})
    end

    local output = _build_target("foo")
    -- A compiler flag probe alone does not mean the scanner actually ran.
    assert(output:find(" foo.cpp -fdeps-format=p1689r5 ", 1, true), "expected native GCC scan of foo.cpp\n" .. output)
    local members = archive()
    no_compat()

    output = _build_target("direct")
    _reuses(output, "direct", source, "foo")
    no_compat()
    os.execv(path.absolute(_binary("direct")), {})

    -- The std.compat provider is still cold. Scanning an inactive importer must not request it.
    output = _build_target("inactive")
    _reuses(output, "inactive", source, "foo")
    no_compat()
    _absent("build/.gens/inactive/**/compat_user.gcm")

    -- Change the same executable's source, not foo's source or configuration.
    os.sleep(1100) -- ensure the edit changes the source's second-resolution timestamp
    io.writefile("build/direct.cpp", [[
import std.compat;
int foo_value();
int main() { return static_cast<int>(::strlen("xmake")) == foo_value() ? 0 : 1; }
]])
    output = _build_target("direct")
    _reuses(output, "direct", source, "foo")
    local bmi = _only(bmi_pattern)
    local object = _only(obj_pattern)
    assert(bmi:startswith(path.absolute("build/.gens/foo") .. path.sep()), bmi)
    assert(object:startswith(path.absolute("build/.objs/foo") .. path.sep()), object)
    _mapped_to(output, "direct", "build/direct.cpp", "std.compat", bmi)
    _links(output, "direct", object)
    assert(archive() == members, "downstream demand changed foo's archive members")
    os.execv(path.absolute(_binary("direct")), {})

    -- Reuse of M alone must request the same provider. Remove only its test outputs
    -- so the earlier direct build cannot satisfy this control by leaving them on disk.
    os.rm(bmi)
    os.rm(object)
    output = _build_target("indirect")
    _reuses(output, "indirect", "compat_user.cppm", "inactive")
    _reuses(output, "inactive", source, "foo")
    assert(_only(bmi_pattern) == bmi and _only(obj_pattern) == object, "expected foo to rebuild std.compat")
    _mapped_to(output, "inactive", "compat_user.cppm", "std.compat", bmi)
    _links(output, "indirect", object)
    assert(archive() == members, "moduleonly activation changed foo's archive members")
    os.execv(path.absolute(_binary("indirect")), {})
end

function test_activation(t)
    _fresh()
    test_build.build_tests("gcc", {compiler = "gcc", platform = platform, version = test_build.gcc_min_ver(), build = _build_activation})
end

function test_std_compat(t)
    local gxx = find_tool("gxx", {version = true})
    if not gxx or not gxx.version or semver.compare(gxx.version, "15") < 0 then
        return t:skip("std.compat requires GCC 15 or later with native scanning")
    end
    local source = _compat_source(gxx.program)
    if not source then
        return t:skip("libstdc++ does not supply a std.compat module source")
    end
    _fresh()
    test_build.build_tests("gcc", {compiler = "gcc", platform = platform, version = "15", stdmodule = true,
        build = function () _build_std_compat(source) end})
end
