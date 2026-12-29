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
-- @author      ruki
-- @file        match_copyfiles.lua
--

-- load modules
local string = require("base/string")
local table = require("base/table")
local utils = require("base/utils")
local path  = require("base/path")
local os    = require("base/os")

local function _index_candidates(candidates)
    local index = {curdir = os.curdir(), files = {}, folded = {}}
    for _, file in ipairs(candidates) do
        local key = path.absolute(file, index.curdir)
        local original = index.files[key]
        index.files[key] = original and table.join(original, file) or file
        if not original then
            local lower = key:lower()
            local folded = index.folded[lower]
            index.folded[lower] = folded and table.join(folded, key) or key
        end
    end
    return index
end

-- The output volume can have different case rules from os.tmpdir(). Two
-- spellings that both exist can also be distinct entries (e.g. Probe/PROBE).
-- Only inspect siblings for an ambiguous component, once per prepare.
local function _case_alias(index, actual, requested)
    index.aliases = index.aliases or {}
    local missing = false
    while actual ~= requested or missing do
        local parent = path.directory(actual)
        if not parent or parent == actual then
            -- A drive letter has no parent entry. Its case does not matter.
            return not missing or not os.fscase()
        end
        local name = path.filename(actual)
        local other = path.filename(requested)
        if missing and name == other then
            -- For an output not yet built, probe an existing directory name.
            other = name == name:lower() and name:upper() or name:lower()
        end
        if name ~= other then
            local alias = index.aliases[actual]
            if alias == nil and os.exists(actual) then
                alias = os.exists(path.join(parent, other))
                if alias then
                    -- The directory walk can add a long-path prefix to the parent.
                    -- Match only the literal entry name, not the parent's spelling.
                    local literal = name:gsub("(%W)", "%%%1")
                    local pattern = "^.*" .. path.sep() .. string.ipattern(literal) .. "$"
                    local _, count = os.find(parent, pattern, 0, -1, nil, nil)
                    alias = count == 1
                end
                index.aliases[actual] = alias
            end
            if alias == false then
                return false
            end
            missing = alias == nil
        end
        actual, requested = parent, path.directory(requested)
    end
    return true
end

local function _candidate(index, file)
    local key = path.absolute(file, index.curdir)
    if index.files[key] then
        return index.files[key]
    end
    local folded = index.folded[key:lower()]
    if folded then
        for _, actual in ipairs(table.wrap(folded)) do
            if _case_alias(index, actual, key) then
                return index.files[actual]
            end
        end
        return nil, true
    end
end

-- os.find skips an excluded directory only when the source pattern also matches it.
local function _excluded(relative, prefix, pattern, excludes)
    while true do
        for _, exclude in ipairs(excludes) do
            if relative:match(exclude) == relative then
                return true
            end
        end
        repeat
            relative = path.directory(relative)
            if relative == "." then
                return false
            end
            local dir = prefix .. relative
        until dir:match(pattern) == dir
    end
end

local function _match_candidates(input, index)
    local pattern, excludes = os._match_pattern(input)

    -- A literal file wins over wildcard expansion and ignores exclusions.
    local candidate, case_miss = _candidate(index, pattern)
    if candidate then
        return {pattern}
    end
    -- os.match falls through to a zero-depth pattern search for a missed
    -- literal. Its pattern can fold case even on a case-sensitive volume.
    if not pattern:find("[*?]") and (not case_miss or os.fscase()) then
        return
    end
    if os.isfile(pattern) or os.isdir(pattern) then
        return
    end

    local rootdir, startpos
    pattern, rootdir, startpos = os._match_root(pattern)
    pattern = path.pattern(pattern)
    local root = path.absolute(rootdir, index.curdir)
    local rootprefix = path.islastsep(root) and root or root .. path.sep()
    local folded_root = rootprefix:lower()
    local prefix = rootdir == "." and "" or (path.islastsep(rootdir) and rootdir or rootdir .. path.sep())
    local srcpaths
    for file in pairs(index.files) do
        if file:startswith(rootprefix) or
           (file:sub(1, #rootprefix):lower() == folded_root and _case_alias(index, file:sub(1, #root), root)) then
            local relative = file:sub(#rootprefix + 1)
            local srcpath = prefix .. relative
            -- Without a star, os.match only visits files directly under the root.
            if (startpos or not relative:find(path.sep(), 1, true)) and srcpath:match(pattern) == srcpath and
               (not excludes or not _excluded(relative, prefix, pattern, excludes)) then
                srcpaths = srcpaths or {}
                table.insert(srcpaths, srcpath)
            end
        end
    end
    return srcpaths
end

-- match the copyfiles for instance
-- e.g.
--
-- add_headerfiles
-- add_configfiles
-- add_installfiles
-- add_extrafiles
function match_copyfiles(instance, filetype, outputdir, opt)
    opt = opt or {}

    -- get copyfiles?
    local copyfiles = opt.copyfiles or instance:get(filetype)
    if not copyfiles then
        return
    end

    -- In candidate mode only the original source keys matter, not destinations.
    local index
    if opt.candidates then
        index = opt._candidate_index or _index_candidates(opt.candidates)
        opt._candidate_index = index
    end
    local extrainfo = not index and table.wrap(instance:extraconf(filetype))

    -- get the source paths and destinate paths
    local srcfiles = {}
    local dstfiles = not index and {}
    local fileinfos = not index and {}
    local srcfiles_removed = {}
    local removed_count = 0
    local removals
    for _, copyfile in ipairs(table.wrap(copyfiles)) do
        local copyfile = copyfile

        -- mark as removed files?
        local removed = false
        local prefix = "__remove_"
        if copyfile:startswith(prefix) then
            copyfile = copyfile:sub(#prefix + 1)
            removed = true
        end

        -- keep the raw pattern for the extraconf lookup, because the extraconf
        -- is indexed by the value before filtering the builtin variables
        local rawfile = copyfile

        -- filter the builtin variables in path, e.g. $(projectdir)/xxx
        --
        -- @note we must filter it before parsing the root directory and stripping
        -- the parentheses, because the builtin variable also uses `$(...)`
        --
        -- @see https://github.com/xmake-io/xmake/issues/7632
        if opt.filter then
            copyfile = opt.filter(copyfile)
        end

        -- get the root directory
        local rootdir
        if not index then
            local count
            rootdir, count = copyfile:gsub("|.*$", ""):gsub("%(.*%)$", "")
            if count == 0 then
                rootdir = nil
            elseif rootdir:trim() == "" then
                rootdir = "."
            end
        end

        -- remove '(' and ')'
        local srcpaths = copyfile:gsub("[%(%)]", "")
        if srcpaths then

            -- get the source paths
            if index then
                if removed then
                    removals = removals or {}
                    table.insert(removals, srcpaths)
                end
                srcpaths = _match_candidates(srcpaths, index)
            else
                srcpaths = os.match(srcpaths)
            end
            if srcpaths and #srcpaths > 0 then
                if removed then
                    removed_count = removed_count + #srcpaths
                    table.join2(srcfiles_removed, srcpaths)
                elseif index then
                    table.join2(srcfiles, srcpaths)
                else

                    -- add the source copied files
                    table.join2(srcfiles, srcpaths)

                    -- get the file info
                    local fileinfo = extrainfo[rawfile] or {}

                    -- get the prefix directory
                    local prefixdir = fileinfo.prefixdir
                    if fileinfo.rootdir then
                        rootdir = fileinfo.rootdir
                    end

                    -- add the destinate copied files
                    for _, srcpath in ipairs(srcpaths) do

                        if outputdir then
                            -- get the destinate directory
                            local dstdir = outputdir
                            if prefixdir then
                                dstdir = path.join(dstdir, prefixdir)
                            end

                            -- the destinate file
                            local dstfile = nil
                            if rootdir then
                                dstfile = path.absolute(path.relative(srcpath, rootdir), dstdir)
                            else
                                dstfile = path.join(dstdir, path.filename(srcpath))
                            end
                            assert(dstfile)

                            -- modify filename
                            if fileinfo.filename then
                                dstfile = path.join(path.directory(dstfile), fileinfo.filename)
                            end

                            -- filter the destinate file path
                            if opt.pathfilter then
                                dstfile = opt.pathfilter(dstfile, fileinfo)
                            end

                            -- add it
                            table.insert(dstfiles, dstfile)
                        end

                        table.insert(fileinfos, fileinfo)
                    end
                end
            end
        end
    end

    -- A removal is a substring match, so an existing file outside the
    -- candidate set can remove an added path too. Only expand these explicit
    -- removals when this group actually requests a candidate.
    if removals and #srcfiles > 0 then
        for _, pattern in ipairs(removals) do
            local paths = os.match(pattern)
            removed_count = removed_count + #paths
            table.join2(srcfiles_removed, paths)
        end
    end

    -- remove all srcfiles which need be removed
    if removed_count > 0 then
        table.remove_if(srcfiles, function (i, srcfile)
            for _, removed_file in ipairs(srcfiles_removed) do
                local pattern = path.translate((removed_file:gsub("|.*$", "")))
                if pattern:sub(1, 2):find('%.[/\\]') then
                    pattern = pattern:sub(3)
                end
                pattern = path.pattern(pattern)
                if srcfile:match(pattern) then
                    if dstfiles and i <= #dstfiles then
                        table.remove(dstfiles, i)
                    end
                    return true
                end
            end
        end)
    end
    if index then
        local selected = opt.selected
        for _, srcfile in ipairs(srcfiles) do
            selected = selected or {}
            local original = _candidate(index, srcfile)
            if type(original) == "table" then
                for _, file in ipairs(original) do
                    selected[file] = true
                end
            else
                selected[original] = true
            end
        end
        return selected
    end
    return srcfiles, dstfiles, fileinfos
end

return match_copyfiles
