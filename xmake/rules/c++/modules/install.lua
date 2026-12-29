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
-- @file        install.lua
--

import("support")
import("scanner")
import("builder")
import("private.core.base.match_copyfiles")

-- Match each installer's own declarations separately from those inherited by
-- its dependents, so one group's removals cannot erase another group's inputs.
function required_bmis(targets, candidates)
    local opt = {candidates = candidates}
    local interface = {interface = true}
    local function collect(target, filetype, visibility)
        local copyfiles = target:get(filetype, visibility)
        if not copyfiles then
            return
        end
        if filetype == "headerfiles" then
            local installfiles = {}
            for _, file in ipairs(table.wrap(copyfiles)) do
                if target:extraconf(filetype, file, "install") ~= false then
                    table.insert(installfiles, file)
                end
            end
            if #installfiles == 0 then
                return
            end
            copyfiles = installfiles
        end
        opt.copyfiles = copyfiles
        opt.selected = match_copyfiles(target, filetype, nil, opt)
    end

    local own, depfiles, depheaders = {}, {}, {}
    for _, target in ipairs(targets) do
        if not own[target] and target:is_enabled() then
            own[target] = true
            collect(target, "installfiles")
            local headers = target:is_library()
            if headers then
                collect(target, "headerfiles")
            end
            for _, dep in ipairs(target:orderdeps()) do
                -- The installer reads interface declarations even when the
                -- dependency disabled its own build during on_load.
                if not depfiles[dep] then
                    depfiles[dep] = true
                    collect(dep, "installfiles", interface)
                end
                if headers and not depheaders[dep] then
                    depheaders[dep] = true
                    collect(dep, "headerfiles", interface)
                end
            end
        end
    end
    return opt.selected
end

function install(target)
    -- we cannot use target:data("cxx.has_modules"),
    -- because on_config will be not called when installing targets
    if support.contains_modules(target) then
        local modules = scanner.get_modules(target)
        builder.generate_metadata(target, modules)
        support.add_installfiles_for_modules(target, modules)
    end
end

function uninstall(target)
    if support.contains_modules(target) then
        local modules = scanner.get_modules(target)
        support.add_installfiles_for_modules(target, modules)
    end
end
