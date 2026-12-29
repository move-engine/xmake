inherit(".test_base")
import("private.core.base.match_copyfiles")

function _write_a(value)
    io.writefile("build/inputs/a.cppm", "export module a;\nimport b;\nexport constexpr int a_value = b_value + " .. value .. ";\n")
end

function _bmi(target, module)
    return os.files(path.join("build/.gens", target, "**", module .. ".gcm"))
end

function _selected(target)
    local a = _bmi(target, "a")
    assert(#a == 1 and #_bmi(target, "b") == 1, "missing A or B for %s", target)
    assert(#_bmi(target, "c") == 0 and #_bmi(target, "d") == 0, "unselected C or D built for %s", target)
    return a[1]
end

function _check_staged(staged, source)
    assert(os.isfile(staged), "install did not stage %s", staged)
    local staged_hash = hash.sha256(staged)
    assert(staged_hash == hash.sha256(source), "staged BMI differs from %s", source)
    return staged_hash
end

function _build()
    local stage = "build/stage"
    os.tryrm(stage)
    os.mkdir("build/inputs")
    _write_a(1)
    for _, target in ipairs({"exact", "wild", "headers"}) do
        assert(#os.files(path.join("build/.gens", target, "**.gcm")) == 0, "expected a clean BMI directory for %s", target)
    end

    os.exec("xmake")
    local exact = _selected("exact")
    local wild = _selected("wild")
    local headers = _selected("headers")
    for _, target in ipairs({"exact", "wild", "headers"}) do
        os.execv("xmake", {"install", "-o", stage, target})
    end
    local staged_exact = path.join(stage, "exact", "a.gcm")
    local before = _check_staged(staged_exact, exact)
    _check_staged(path.join(stage, "wild", path.filename(path.directory(wild)), "a.gcm"), wild)
    _check_staged(path.join(stage, "include", "a.gcm"), headers)
    assert(#os.files(path.join(stage, "**/b.gcm")) == 0, "staged the transitive BMI without an install request")

    local mtime = os.mtime(exact)
    os.sleep(1100) -- file modification times have one-second resolution
    _write_a(2)
    -- Enabling stage_exact adds its private removal to the set of declarations.
    -- It must not cancel the separate interface request inherited by exact.
    local enabled = {envs = {XMAKE_TEST_ENABLE_STAGE_EXACT = "1"}}
    os.execv("xmake", {"build", "exact"}, enabled)
    assert(_selected("exact") == exact and os.mtime(exact) > mtime, "exact BMI did not rebuild")
    os.execv("xmake", {"install", "-o", stage, "exact"}, enabled)
    assert(_check_staged(staged_exact, exact) ~= before, "staged BMI did not change after editing A")
end

function main()
    -- Compare clean and warm selection with the actual output filesystem.
    local probe = path.join("build", "Probe", "x.gcm")
    os.mkdir(path.directory(probe))
    local function check_case(pattern, candidate)
        candidate = candidate or probe
        os.rm(candidate)
        local function selected()
            local files = match_copyfiles(nil, "installfiles", nil, {candidates = {candidate}, copyfiles = {pattern}})
            return files and files[candidate] or false
        end
        local clean = selected()
        io.writefile(candidate, "x")
        local actual = #os.files(pattern) > 0
        assert(clean == actual and selected() == actual, "case mismatch for %s", pattern)
        os.rm(candidate)
    end
    check_case("build/Probe/X.gcm")
    check_case("build/PROBE/x.gcm")
    check_case("build/PROBE/*.gcm")
    -- Both names can exist without denoting the same directory.
    os.mkdir("build/PROBE")
    check_case("build/PROBE/x.gcm")
    check_case("build/PROBE/*.gcm")
    check_case("build/Probe/*.gcm")
    local absolute = path.absolute(probe)
    local drive = absolute:match("^(%a):")
    if drive then
        local other = (drive == drive:upper() and drive:lower() or drive:upper()) .. absolute:sub(2)
        check_case(other)
        check_case(path.join(path.directory(other), "*.gcm"))
    end
    -- A long absolute parent can acquire a prefix during directory enumeration.
    local longdir = path.absolute("build")
    for _ = 1, 2 do
        longdir = path.join(longdir, ("long"):rep(33))
        os.mkdir(longdir)
    end
    check_case(path.join(longdir, "X.gcm"), path.join(longdir, "x.gcm"))
    -- The ordinary removal pass matches substrings. Both an existing file
    -- and a wildcard that expands to it remove the nested future output.
    local file = path.join("build", "b.cppm")
    for _, removal in ipairs({"b.cppm", "*.cppm"}) do
        local selected = match_copyfiles(nil, "installfiles", nil, {candidates = {file}, copyfiles = {file, "__remove_" .. removal}})
        assert(not (selected and selected[file]), "ignored removal of %s via %s", file, removal)
    end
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
