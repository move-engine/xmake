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
-- @file        remove_packages.lua
--

-- imports
import("core.base.option")
import("core.base.hashset")
import("core.package.package")
import("lib.lua.pcall")

-- get package configs string
function _get_package_configs_str(manifest_file)
    local manifest = os.isfile(manifest_file) and io.load(manifest_file)
    if manifest then
        local configs = {}
        for k, v in pairs(manifest.configs) do
            if type(v) == "boolean" then
                table.insert(configs, k .. ":" .. (v and "y" or "n"))
            else
                table.insert(configs, k .. ":" .. string.serialize(v, {strip = true, indent = false}))
            end
        end
        local configs_str = #configs > 0 and "[" .. table.concat(configs, ", ") .. "]" or ""
        local limitwidth = math.floor(os.getwinsize().width * 2 / 3)
        if #configs_str > limitwidth then
            configs_str = configs_str:sub(1, limitwidth) .. " ..)"
        end
        return configs_str
    end
end

-- has reference from project?
-- @see https://github.com/xmake-io/xmake/issues/3679
function _has_reference_from_project(projectdir, packagedir)
    local project_references_file = path.join(projectdir, ".xmake", os.host(), os.arch(), "cache", "references")
    if os.isfile(project_references_file) then
        local ok, references = pcall(io.load, project_references_file)
        if not ok or type(references) ~= "table" or type(references.packages) ~= "table" then
            -- A concurrent configuration may be rewriting its local cache.
            return true
        end
        return hashset.from(references.packages):has(packagedir)
    end
end

-- Inspect and (after confirmation) recheck under the same variant lock.
function _candidate(dir, clean, remove)
    if not os.isdir(dir) or package.installdir_busy(dir) then
        return
    end
    local manifest = path.join(dir, "manifest.txt")
    local status
    if os.emptydir(dir) then
        status = "empty"
    elseif not os.isfile(manifest) then
        status = "invalid"
    else
        status = "unused"
        local file = path.join(dir, "references.txt")
        if os.isfile(file) then
            local ok, references = pcall(io.load, file)
            if not ok or type(references) ~= "table" then
                -- Unknown ownership is not evidence of an unused installation.
                if clean then
                    return
                end
                references = {}
                status = "invalid"
            end
            for projectdir in pairs(references) do
                if os.isdir(projectdir) and _has_reference_from_project(projectdir, dir) then
                    if clean then
                        return
                    end
                    status = "used"
                    break
                end
            end
        end
    end
    if remove then
        if os.isfile(manifest) then
            os.rm(manifest)
        end
        os.rm(dir)
    else
        return status, _get_package_configs_str(manifest) or "[]"
    end
end

function _remove_packagedirs(packagedir, opt)
    local package_name = path.filename(packagedir)
    for _, versiondir in ipairs(os.dirs(path.join(packagedir, "*"))) do
        local version = path.filename(versiondir)
        for _, dir in ipairs(os.dirs(path.join(versiondir, "*"))) do
            local status, configs = package.with_installdir(dir, _candidate, dir, opt.clean)
            if status then
                local description = string.format("remove ${color.dump.string}%s-%s${clear}/${yellow}%s${clear}\n  -> ${dim}%s${clear} (${red}%s${clear})", package_name, version, path.filename(dir), configs, status)
                if utils.confirm({default = true, description = description}) then
                    package.with_installdir(dir, _candidate, dir, opt.clean, true)
                end
            end
        end
    end
end

-- remove the given or all packages
--
-- @param package_names     the package names list, support lua pattern
-- @param opt               the options, only clean unused packages if pass `{clean = true}`
--
function main(package_names, opt)
    opt = opt or {}
    local installdir = package.installdir()
    if package_names then
        for _, package_name in ipairs(package_names) do
            for _, packagedir in ipairs(os.dirs(path.join(installdir, package_name:sub(1, 1), package_name))) do
                _remove_packagedirs(packagedir, opt)
            end
        end
    else
        for _, packagedir in ipairs(os.dirs(path.join(installdir, "*", "*"))) do
            _remove_packagedirs(packagedir, opt)
        end
    end
end


