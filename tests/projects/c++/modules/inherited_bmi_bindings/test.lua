inherit(".test_base")

function _bmi(target, name)
    local files = os.files(path.join("build", ".gens", target, "**", name .. ".gcm"))
    assert(#files == 1, "expected one %s BMI for %s, got %d", name, target, #files)
    return path.unix(path.absolute(files[1]))
end

function _mapper(output, unit)
    local _, marker = output:find("mapper file for " .. unit, 1, true)
    local start = marker and output:find("\n", marker, true)
    local stop = start and output:find("\n--------", start, true)
    assert(stop, "expected a GCC mapper for %s:\n%s", unit, output)
    return output:sub(start, stop - 1)
end

function _binding(mapper, name)
    local file = mapper:match("\n" .. name .. " ([^\r\n]+)")
    return file and path.unix(file)
end

function _build()
    os.mkdir("build")
    io.writefile("build/left.cppm", "export module left;\nexport constexpr int left_value = 7;\n")
    io.writefile("build/right.cppm", "export module right;\nexport constexpr int right_value = 19;\n")
    local function write_slots(primary_slot, spare_slot, dep)
        io.writefile(primary_slot, format("export module primary;\nimport %s;\nexport constexpr int primary_value = %s_value;\n", dep, dep))
        io.writefile(spare_slot, "export module spare;\nexport constexpr int spare_value = 0;\n")
    end
    write_slots("build/slot1.cppm", "build/slot2.cppm", "left")

    local opt = {envs = {XMAKE_TEST_INHERITED_BMI_REUSE = "0"}}
    local function build(jobs, ...)
        return os.iorunv("xmake", {"build", "-j" .. jobs, "-D", ...}, opt)
    end
    local function check_app(expected)
        local actual = os.iorunv("xmake", {"run", "app"}, opt):trim()
        assert(actual == expected, "expected app to print %s, got %s", expected, actual)
    end

    -- The implementation unit's `module primary;` is app's only request for the interface.
    local output = build(1, "app")
    local local_primary = _bmi("app", "primary")
    assert(_binding(_mapper(output, "implementation.mpp"), "primary") == local_primary,
           "the implementation unit did not select its inherited BMI")
    check_app("7")

    -- Change only the reuse policy. Both the provider and consumer sources are unchanged.
    opt.envs.XMAKE_TEST_INHERITED_BMI_REUSE = "1"
    output = build(2, "unrelated", "app")
    local original = _bmi("provider", "primary")
    assert(_binding(_mapper(output, "implementation.mpp"), "primary") == original,
           "the implementation unit did not switch from its local BMI to the owner's BMI")
    check_app("7")
    local unrelated = _bmi("unrelated", "unrelated")
    local unrelated_time = os.mtime(unrelated)

    -- The owner changes which source provides primary and what it imports. Neither
    -- the list of source paths nor any consumer source changes. Leave the old BMI on disk.
    os.sleep(1100) -- file modification times have one-second resolution
    write_slots("build/slot2.cppm", "build/slot1.cppm", "right")
    output = build(1, "provider")
    local owner_mapper = _mapper(output, "primary (")
    local current = _binding(owner_mapper, "primary")
    assert(current and current ~= original and os.isfile(current) and os.isfile(original),
           "expected a new primary BMI path with the old BMI still on disk")
    assert(_binding(owner_mapper, "right") == _bmi("provider", "right") and not _binding(owner_mapper, "left"),
           "the owner did not switch its imported BMI from left to right")
    check_app("7")

    output = build(2, "app", "unrelated")
    assert(_binding(_mapper(output, "implementation.mpp"), "primary") == current,
           "the implementation unit did not select the owner's new primary BMI")
    assert(not output:find("scanning.module.deps", 1, true), "re-entry unexpectedly rescanned sources:\n%s", output)
    check_app("19")
    assert(os.mtime(unrelated) == unrelated_time, "rebuilt the unrelated BMI")

    output = build(2, "unrelated", "app")
    for _, action in ipairs({"scanning.module.deps", "compiling", "archiving", "linking"}) do
        assert(not output:find(action, 1, true), "unchanged build repeated %s:\n%s", action, output)
    end

    -- Change just the owner's imports, not its source, name or BMI path.
    -- A new import also has to be validated against the consumer's map.
    os.sleep(1100)
    write_slots("build/slot2.cppm", "build/slot1.cppm", "left")
    build(1, "provider")
    output = build(2, "app", "unrelated")
    assert(_binding(_mapper(output, "implementation.mpp"), "primary") == current)
    check_app("7")
    assert(os.mtime(unrelated) == unrelated_time, "rebuilt the unrelated BMI")
    build(2, "-r", "app")
    check_app("7")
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
