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
-- @file        gcc/scanner.lua
--

-- imports
import("core.base.json")
import("core.base.semver")
import("core.project.depend")
import("utils.progress")
import("support")
import("builder")
import(".scanner", {inherit = true})

-- scan module dependencies
function scan_dependency_for(target, sourcefile, rescan, opt)

    local compinst = target:compiler("cxx")
    local compflags = compinst:compflags({sourcefile = sourcefile, target = target, sourcekind = "cxx"})
    local depsformatflag = support.get_depsflag(target, "p1689r5")
    local depsfileflag = support.get_depsfileflag(target)
    local depstargetflag = support.get_depstargetflag(target)
    local fallbackscanner = target:policy("build.c++.modules.fallbackscanner") or
                            target:policy("build.c++.modules.gcc.fallbackscanner") or
                            target:policy("build.c++.gcc.fallbackscanner")
    local nativescan = depsformatflag and depsfileflag and depstargetflag and not fallbackscanner
    local dependfile = target:dependfile(sourcefile)
    local values = {compinst:program(), compflags, nativescan and "gcc-native-deps" or "gcc-fallback-deps"}
    if not rescan and not depend.is_changed(depend.load(dependfile) or {}, {values = values, lastmtime = os.mtime(dependfile), timecache = true}) then
        return false
    end

    if opt.progress and not os.getenv("XMAKE_IN_COMPILE_COMMANDS_PROJECT_GENERATOR") then
        progress.show(opt.progress, "${clear}scanning.module.deps %s", sourcefile)
    end
    local outputdir = support.get_outputdir(target, sourcefile, {scan = true})
    local jsonfile = path.translate(path.join(outputdir, path.filename(sourcefile) .. ".json"))
    local ifile = path.translate(path.join(outputdir, path.filename(sourcefile) .. ".i"))
    local dfile = path.translate(path.join(outputdir, path.filename(sourcefile) .. ".d"))
    -- Place scan output flags after project flags so GCC writes our dependency file.
    local scanflags = {"-E", "-x", "c++", "-MQ", jsonfile, "-MD", "-MF", dfile}
    if nativescan then
        local argv = table.join(compflags, scanflags, {sourcefile, depsformatflag, depsfileflag .. jsonfile, depstargetflag .. target:objectfile(sourcefile), "-o", ifile})
        os.vrunv(compinst:program(), argv)
    else
        if not (depsformatflag and depsfileflag and depstargetflag) then
            wprint("GCC doesn't support module scanning ! using fallback scanner")
        end
        fallback_generate_dependencies(target, jsonfile, sourcefile, function (file)
            -- Preprocess without module flags because imported BMIs may not exist yet.
            local flags = table.clone(compflags)
            table.remove_if(flags, function (_, flag) return flag:startswith("-fmodule") end)
            os.vrunv(compinst:program(), table.join(flags, scanflags, {file, "-o", ifile}))
            return io.readfile(ifile)
        end)
    end
    os.rm(ifile)
    depend.save({moduleinfo = io.readfile(jsonfile), files = {sourcefile}, values = values,
                 depfiles_format = "gcc", depfiles = io.readfile(dfile, {continuation = "\\"})}, dependfile)
    os.rm(dfile)
    return true
end
