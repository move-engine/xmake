--!A cross-platform build utility based on Lua
--
-- Licensed under the Apache License, Version 2.0 (the "License");
-- you may not use this file except in compliance with the License.
-- You may obtain a copy of the License at
--
--     http://www.apache.org/licenses/LICENSE-2.0
--
-- Unless required by applicable law or agreed to in writing, software
-- distributed under the License is distributed on an "AS IS" BASIS,
-- WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
-- See the License for the specific language governing permissions and
-- limitations under the License.
--
-- Copyright (C) 2015-present, Xmake Open Source Community.
--
-- @author      ruki, Arthapz
-- @file        clang/scanner.lua
--

-- imports
import("core.base.json")
import("core.base.semver")
import("core.base.option")
import("core.project.depend")
import("utils.progress")
import("support")
import(".scanner", {inherit = true})

-- scan module dependencies
function scan_dependency_for(target, sourcefile, rescan, opt)

    local compinst = target:compiler("cxx")
    local compflags = compinst:compflags({sourcefile = sourcefile, target = target, sourcekind = "cxx"})
    local has_clangscandepssupport = support.has_clangscandepssupport(target)
    local fallbackscanner = target:policy("build.c++.modules.fallbackscanner") or
                            target:policy("build.c++.modules.clang.fallbackscanner") or
                            target:policy("build.c++.clang.fallbackscanner")
    local nativescan = has_clangscandepssupport and not fallbackscanner
    local dependfile = target:dependfile(sourcefile)
    local values = {compinst:program(), compflags, nativescan and "clang-scan-deps-md" or "clang-fallback-deps"}
    if not rescan and not depend.is_changed(depend.load(dependfile) or {}, {
        values = values, lastmtime = os.mtime(dependfile), timecache = true, hashfiles = true
    }) then
        return false
    end

    if opt.progress and not os.getenv("XMAKE_IN_COMPILE_COMMANDS_PROJECT_GENERATOR") then
        progress.show(opt.progress, "${clear}generating.module.deps %s", sourcefile)
    end

    local outputdir = support.get_outputdir(target, sourcefile, {scan = true})
    local jsonfile = path.translate(path.join(outputdir, path.filename(sourcefile) .. ".json"))
    local dfile = path.translate(path.join(outputdir, path.filename(sourcefile) .. ".d"))
    if nativescan then
        -- We need absolute path of clang to use clang-scan-deps
        -- See https://clang.llvm.org/docs/StandardCPlusPlusModules.html#possible-issues-failed-to-find-system-headers
        local clang_path = compinst:program()
        if not path.is_absolute(clang_path) then
            clang_path = support.get_clang_path(target) or compinst:program()
        end
        local clangscandeps = support.get_clang_scan_deps(target)
        local dependency_flags = table.join({"--format=p1689", "--",
                                             clang_path, "-x", "c++"}, compflags,
                                            {"-c", sourcefile, "-o", target:objectfile(sourcefile),
                                             "-MD", "-MT", jsonfile, "-MF", dfile})
        if option.get("verbose") then
            print(os.args(table.join(clangscandeps, dependency_flags)))
        end
        local outdata, errdata = os.iorunv(clangscandeps, dependency_flags,
            {envs = compinst:runenvs()})
        assert(outdata, errdata)

        io.writefile(jsonfile, outdata)
    else
        if not has_clangscandepssupport then
            raise("clang-scan-deps not found alongside %s; fallback module scanning is disabled", compinst:program())
        end
        fallback_generate_dependencies(target, jsonfile, sourcefile, function(file)
            local keepsystemincludesflag = support.get_keepsystemincludesflag(target)
            local flags = table.clone(compflags)
            -- Preserve the language standard for preprocessing, but do not load BMIs
            -- of imported modules before their dependencies have been scanned.
            table.remove_if(flags, function(_, flag)
                return flag:startswith("-fmodule") or flag:startswith("-fvisibility")
            end)
            local ifile = path.translate(path.join(outputdir, path.filename(file) .. ".i"))
            local preprocessflags
            if target:has_tool("cxx", "clang_cl") then
                preprocessflags = {"/clang:-fno-cxx-modules", "/P", "/TP", file, "/Fi" .. ifile}
            else
                preprocessflags = {"-fno-cxx-modules", "-E", "-x", "c++", "-MD", "-MT", jsonfile, "-MF", dfile, file, "-o", ifile}
            end
            flags = table.join(flags or {}, keepsystemincludesflag or {}, preprocessflags)
            os.vrunv(compinst:program(), flags, {envs = compinst:runenvs()})
            local content = io.readfile(ifile)
            os.rm(ifile)
            return content
        end)
    end

    local depfiles = os.isfile(dfile) and io.readfile(dfile, {continuation = "\\"}) or nil
    if os.isfile(dfile) then
        os.rm(dfile)
    end
    depend.save({moduleinfo = io.readfile(jsonfile), files = {sourcefile}, values = values,
                 depfiles_format = depfiles and "gcc" or nil, depfiles = depfiles}, dependfile, {hashfiles = true})
    return true
end

