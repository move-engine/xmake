for _, name in ipairs({"gcc", "clang", "msvc"}) do
    target(name)
        set_kind("phony")
        on_build(function (target)
            if target:name() == "msvc" then
                assert(target:has_tool("cxx", "cl"))
                local compiler = target:compiler("cxx")
                local function supports(flags)
                    return compiler:has_flags(flags, "cxxflags", {tryrun = true, force = true})
                end
                -- C5072 (no debug info) and C4100 (unused arguments) are not invalid options.
                assert(supports("-fsanitize=address"), "MSVC rejected AddressSanitizer")
                assert(supports("-W4"), "MSVC rejected -W4")
                assert(not supports({"-W4", "-unknownflag"}), "MSVC accepted an unknown option")
            else
                if target:name() == "gcc" then
                    assert(target:has_tool("cxx", "gcc", "gxx"))
                else
                    assert(target:has_tool("cxx", "clang", "clangxx"))
                end
                -- Unlike <vector>, this header needs the fallback scanner's search path probe.
                import("rules.c++.modules.support", {rootdir = os.programdir()})
                assert(os.isfile(support.find_angle_header_file(target, "stddef.h")))
            end
        end)
    target_end()
end
