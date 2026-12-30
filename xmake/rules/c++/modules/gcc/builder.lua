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
-- @file        gcc/builder.lua
--

-- imports
import("core.base.json")
import("core.base.option")
import("core.base.semver")
import("utils.progress")
import("private.action.build.object", {alias = "objectbuilder"})
import("core.tool.compiler")
import("core.project.depend")
import("support")
import(".mapper")
import(".builder", {inherit = true})

-- get flags for building a headerunit
function _make_headerunitflags(target, headerunit_mapper, headerunit)
    local module_headerflag = support.get_moduleheaderflag(target)
    local module_mapperflag = support.get_modulemapperflag(target)
    assert(module_headerflag, "compiler(gcc): does not support c++ header units!")

    local headertype = (headerunit.method == "include-angle") and "system" or "user"
    local includedir = headertype == "user" and "-I" .. path.directory(headerunit.sourcefile)
    return table.join(includedir and {includedir} or {},
                      {"-x", "c++-" .. headertype .. "-header",
                      module_mapperflag .. headerunit_mapper,
                     module_headerflag .. headertype})
end

-- Use the import spelling so GCC retains the include-search position for include_next.
-- @see https://github.com/xmake-io/xmake/issues/7880
function _get_headerunit_sourcefile(module)
    if module.method == "include-angle" then
        return module.lookupname or path.filename(module.sourcefile)
    end
    return path.filename(module.sourcefile)
end

-- GCC mapper keys distinguish relative header paths from named modules with ./.
function _get_headerunit_mappername(sourcefile)
    return path.is_absolute(sourcefile) and sourcefile or path.join("./", sourcefile)
end

-- do compile
function _compile(target, flags, module, opt, dependinfo)

    opt = opt or {}
    local sourcefile = opt.headerunit and _get_headerunit_sourcefile(module) or module.sourcefile
    local outputfile = opt.headerunit and module.bmifile or module.objectfile
    local dryrun = option.get("dry-run")
    local compinst = target:compiler("cxx")
    local compflags = compinst:compflags({sourcefile = module.sourcefile, target = target, sourcekind = "cxx"})
    flags = table.join(compflags or {}, flags or {})

    -- trace
    local cmd
    if option.get("verbose") then
        cmd = "\n" .. compinst:compcmd(sourcefile, outputfile, {target = target, compflags = flags, rawargs = true})
    end
    local mapper_str
    if option.get("diagnosis") then
        if opt.headerunit then
            mapper_str = format("\n${dim color.warning}mapper file for %s (%s) --------\n%s\n--------", sourcefile, module.name, io.readfile(opt.mapper_file):trim())
        elseif module.name  then
            mapper_str = format("\n${dim color.warning}mapper file for %s (%s) --------\n%s\n--------", module.name, sourcefile, io.readfile(opt.mapper_file):trim())
        else
            mapper_str = format("\n${dim color.warning}mapper file for %s --------\n%s\n--------", sourcefile, io.readfile(opt.mapper_file):trim())
        end
    end
    show_progress(target, module, table.join(opt, {cmd = cmd, suffix = mapper_str}))

    -- do compile
    if not dryrun then
        assert(compinst:compile(sourcefile, outputfile, {target = target, compflags = flags}))
        if dependinfo then
            save_module_dependencies(target, module, dependinfo)
        end
    end
end

-- do compile for batchcmds
-- @note we need to use batchcmds:compilev to translate paths in compflags for generator, e.g. -Ixx
function _batchcmds_compile(batchcmds, target, flags, module, opt)
    local sourcefile = opt.headerunit and _get_headerunit_sourcefile(module) or module.sourcefile
    local outputfile = opt.headerunit and module.bmifile or module.objectfile
    local compinst = target:compiler("cxx")
    local compflags = compinst:compflags({sourcefile = module.sourcefile, target = target, sourcekind = "cxx"})
    flags = table.join("-c", compflags or {}, flags or {}, {"-o", outputfile, sourcefile})

    -- trace
    local cmd
    if option.get("verbose") then
        cmd = "\n" .. compinst:compcmd(sourcefile, outputfile, {target = target, compflags = flags, rawargs = true})
    end
    local mapper_str
    if option.get("diagnosis") then
        if opt.headerunit then
            mapper_str = format("\n${dim color.warning}mapper file for %s (%s) --------\n%s\n--------", sourcefile, module.name, io.readfile(opt.mapper_file):trim())
        elseif module.name  then
            mapper_str = format("\n${dim color.warning}mapper file for %s (%s) --------\n%s\n--------", module.name, sourcefile, io.readfile(opt.mapper_file):trim())
        else
            mapper_str = format("\n${dim color.warning}mapper file for %s --------\n%s\n--------", sourcefile, io.readfile(opt.mapper_file):trim())
        end
    end
    show_progress(target, module, table.join(opt, {cmd = cmd, suffix = mapper_str, batchcmds = batchcmds}))

    -- do compile
    batchcmds:compilev(flags, {compiler = compinst, sourcekind = "cxx", verbose = false})
end

-- The mapper path is a saved compiler flag. Change it when the bindings change,
-- not when os.tmpdir() rolls over. @see https://github.com/move-engine/xmake/issues/10
function _write_mapper_file(target, module, mapper_content)
    local mapperdir = target:data("cxx.modules.gcc.mapperdir")
    if not mapperdir then
        -- Projects can share an autogendir, and build.intermediate_directory can be disabled.
        local key = hash.strhash128(os.projectdir() .. "\0" .. support.cachekey(target))
        mapperdir = path.join(target:autogendir(), "rules", "bmi", "mappers", key)
        target:data_set("cxx.modules.gcc.mapperdir", mapperdir)
    end
    local filename = support.get_modulehash(module.sourcefile) .. "-" .. hash.strhash128(mapper_content) .. ".mapper.txt"
    local mapper_path = path.join(mapperdir, filename)
    -- GCC also lists the mapper in object depfiles. Project generation must preserve its mtime.
    if not os.isfile(mapper_path) or io.readfile(mapper_path, {encoding = "binary"}) ~= mapper_content then
        io.writefile(mapper_path, mapper_content, {encoding = "binary"})
    end
    return mapper_path
end

-- generate a module mapper file for build a headerunit
function _generate_headerunit_modulemapper_file(target, headerunit)
    local sourcefile = _get_headerunit_mappername(headerunit.sourcefile)
    local mapper_content = "$root " .. path.directory(headerunit.sourcefile) .. "\n" ..
                           path.unix(sourcefile) .. " " .. path.unix(path.absolute(headerunit.bmifile)) .. "\n\n"
    return _write_mapper_file(target, headerunit, mapper_content)
end

function _get_maplines(target, module)

    local maplines = {}
    if module.name then
        table.insert(maplines, module.name .. " " .. path.absolute(module.bmifile))
    end
    for dep_name, dep_module in table.orderpairs(module.deps) do
        local key = dep_name
        if dep_module.headerunit then
            key = dep_name .. dep_module.key
        end
        local dep_module_mapped = mapper.get(target, key)
        assert(dep_module_mapped, "module dependency %s required for %s not found", dep_name, module.name or module.sourcefile)
        local mapline
        local name = dep_name
        if dep_module_mapped.headerunit then
            name = dep_module_mapped.method == "include-angle" and _get_headerunit_mappername(dep_module_mapped.sourcefile) or path.join("./", path.directory(module.sourcefile), dep_name)
        end
        mapline = path.unix(name) .. " " .. path.unix(path.absolute(dep_module_mapped.bmifile))
        table.insert(maplines, mapline)

        -- append deps
        if dep_module.deps then
            local deps = _get_maplines(target, {name = dep_module.name, deps = dep_module.deps, sourcefile = dep_module.sourcefile})
            table.join2(maplines, deps)
        end
    end

    -- remove duplicates
    return table.unique(maplines)
end

-- Remove only our argument group. Other rules may have appended flags since
-- the compile, and the next scan must not depend on the previous mapper.
function clear_mapperflags(mapperflags)
    for target, files in pairs(mapperflags) do
        for sourcefile, group in pairs(files) do
            local fileconfig = target:fileconfig(sourcefile)
            local flags = fileconfig and fileconfig.force and fileconfig.force.cxxflags
            local index = type(flags) == "table" and table.find_first(flags, group)
            if index then
                table.remove(flags, index)
            end
        end
    end
end

-- Attach the same mapper to real builds and generated commands before checking dependencies.
function _append_modulemapper_flag(target, module)
    if module.deps then
        local maplines = _get_maplines(target, module)
        table.insert(maplines, 1, "$root " .. path.unix(os.projectdir()))
        local mapper_path = _write_mapper_file(target, module, table.concat(maplines, "\n") .. "\n")
        local flag = support.get_modulemapperflag(target) .. mapper_path
        local cache = support.buildcache()
        local group = cache:get3("gcc.mapperflags", target, module.sourcefile)
        if group then
            group[1] = flag
        else
            group = {flag}
            target:fileconfig_add(module.sourcefile, {force = {cxxflags = {group}}})
            cache:set3("gcc.mapperflags", target, module.sourcefile, group)
        end
        return mapper_path
    end
end

-- build module file for batchjobs / jobgraph
function make_module_job(target, module, opt)

    local module_onlyflag = support.get_moduleonlyflag(target)
    local module_flag = support.get_modulesflag(target)
    local dryrun = option.get("dry-run")
    local module_mapper = _append_modulemapper_flag(target, module)

    local build, _, dependinfo = should_build(target, module)
    local bmi = opt and opt.bmi
    local objectfile = opt and opt.objectfile

    if build then
        if not dryrun then
            local objectdir = path.directory(module.objectfile)
            if not os.isdir(objectdir) then
                os.mkdir(objectdir)
            end
            if module.bmifile then
                local bmidir = path.directory(module.bmifile)
                if not os.isdir(bmidir) then
                    os.mkdir(bmidir)
                end
            end
        end

        local flags = {"-x", "c++"}
        if support.has_module_extension(module.sourcefile) or module.name then
            if bmi then
                if objectfile then
                    table.insert(flags, module_flag)
                else
                    table.insert(flags, module_flag)
                    table.insert(flags, module_onlyflag)
                end
            end
            _compile(target, flags, module, table.join(opt or {}, {mapper_file = module_mapper}), dependinfo)
        elseif not dryrun then
            os.tryrm(module.objectfile) -- force rebuild for .cpp files
        end
    end
end

-- build module file for batchcmds
function make_module_buildcmds(target, batchcmds, module, opt)

    local module_onlyflag = support.get_moduleonlyflag(target)
    local module_flag = support.get_modulesflag(target)
    local module_mapper = _append_modulemapper_flag(target, module)
    local build = should_build(target, module)
    local bmi = opt and opt.bmi
    local objectfile = opt and opt.objectfile

    if build then
        local objectdir = path.directory(module.objectfile)
        batchcmds:mkdir(objectdir)
        if module.bmifile then
            local bmidir = path.directory(module.bmifile)
            batchcmds:mkdir(bmidir)
        end

        local flags = {"-x", "c++"}
        if support.has_module_extension(module.sourcefile) or module.name then
            if bmi then
                if objectfile then
                    table.insert(flags, module_flag)
                else
                    table.insert(flags, module_flag)
                    table.insert(flags, module_onlyflag)
                end
            end
            _batchcmds_compile(batchcmds, target, flags, module, table.join(opt, {batchcmds = batchcmds, mapper_file = module_mapper}))
        else
            batchcmds:rm(module.objectfile) -- force rebuild for .cpp files
        end
    end
    return os.mtime(module.objectfile)
end

-- build headerunit file for batchjobs / jobgraph
function make_headerunit_job(target, headerunit, opt)
    local build, _, dependinfo = should_build(target, headerunit)
    if build then
        local headerunit_mapper = _generate_headerunit_modulemapper_file(target, headerunit)
        _compile(target,
                 _make_headerunitflags(target, headerunit_mapper, headerunit),
                 headerunit, table.join(opt, {mapper_file = headerunit_mapper, headerunit = true}), dependinfo)
    end
end

-- build headerunit file for batchcmds
function make_headerunit_buildcmds(target, batchcmds, headerunit, opt)
    local compinst = compiler.load("cxx", {target = target})
    local compflags = compinst:compflags({sourcefile = headerunit.sourcefile, target = target, sourcekind = "cxx"})
    local depvalues = {compinst:program(), compflags}

    local build = should_build(target, headerunit)
    if build then
        local headerunit_mapper = _generate_headerunit_modulemapper_file(target, headerunit)
        _batchcmds_compile(batchcmds, target,
                     _make_headerunitflags(target, headerunit_mapper, headerunit),
                     headerunit, table.join(opt, {mapper_file = headerunit_mapper, headerunit = true}))
        batchcmds:add_depfiles(headerunit.sourcefile)
    end
    batchcmds:add_depvalues(depvalues)
end

