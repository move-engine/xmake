--!A cross-platform build utility based on Lua
-- Licensed under the Apache License, Version 2.0 (https://www.apache.org/licenses/LICENSE-2.0)

local io        = require("base/io")
local os        = require("base/os")
local path      = require("base/path")
local scheduler = require("base/scheduler")
local table     = require("base/table")

local store = {}
local owners = {}
local readers = {}

-- Physical install paths, not package names or the caller's cache, identify
-- conflicts. Never unlink the locks, even when removing the last variant.
-- Serialize coroutines too: a process-scoped lock cannot exclude a sibling,
-- and closing a second handle can drop the first handle's lock.
function store.locked(dir, callback, ...)
    local task = scheduler:co_running()
    local owner = owners[dir]
    if owner and owner.task == task then
        return callback(...)
    end
    local key = dir .. ".lock"
    if task then
        assert(scheduler:co_lock(key))
    end
    local lock, err = io.openlock(key)
    local function run(...)
        assert(lock, err)
        if task then
            while not lock:trylock() do
                assert(scheduler:co_sleep(50))
            end
        else
            assert(lock:lock())
        end
        owners[dir] = {task = task}
        return callback(...)
    end
    local result = table.pack(pcall(run, ...))
    owners[dir] = nil
    if lock then
        lock:close()
    end
    if task then
        assert(scheduler:co_unlock(key))
    end
    if not result[1] then
        error(result[2], 0)
    end
    return table.unpack(result, 2, result.n)
end

-- A successful lookup can precede saving the project's reverse reference by
-- several builds. Keep a shared use lock through the rest of this invocation.
function store.use(dir)
    -- Validation can discover tools in its own provisional installation.
    -- The writer already excludes cleanup; do not retain a failed attempt.
    if owners[dir] and owners[dir].pending then
        return
    end
    if not readers[dir] then
        local lock = assert(io.openlock(dir .. ".use"))
        assert(lock:lock({shared = true}))
        readers[dir] = lock
    end
end

-- Called under the variant lock: no new reader can enter before deletion.
function store.busy(dir, replacing)
    if readers[dir] then
        if not replacing then
            return true
        end
        -- This process fetched the old version to compare its dependencies.
        readers[dir]:close()
        readers[dir] = nil
    end
    local lock = assert(io.openlock(dir .. ".use"))
    local free = lock:trylock()
    lock:close()
    return not free
end

local function replace(source, target)
    -- Do not allow a copy/delete fallback, even when a reader denies rename.
    if not os.rename(source, target, true) then
        os.raise("cannot publish %s: %s", target, os.strerror())
    end
end

local function save(file, data)
    local out = assert(io.open(file, "wb"))
    local ok, err = out:save(data, {orderkeys = true})
    if ok then
        ok, err = out:flush()
    end
    local closed, closeerr = out:close()
    assert(ok, err)
    assert(closed, closeerr)
end

function store.reference(dir)
    if owners[dir] and owners[dir].pending then
        return
    end
    local projectdir = os.projectdir()
    if projectdir and os.isdir(projectdir) then
        local file = path.join(dir, "references.txt")
        local refs = os.isfile(file) and assert(io.load(file)) or {}
        local date = os.date("%y%m%d")
        if refs[projectdir] ~= date then
            refs[projectdir] = date
            save(file .. ".tmp", refs)
            replace(file .. ".tmp", file)
        end
    end
    store.use(dir)
end

-- Recipes must build at their final prefix (it can be embedded in binaries).
-- Only the installing coroutine may fetch against the provisional manifest.
function store.manifest(dir)
    local owner = owners[dir]
    if owner and owner.task == scheduler:co_running() and owner.pending then
        return owner.pending
    end
    return path.join(dir, "manifest.txt")
end

function store.stage(dir, manifest)
    local pending = path.join(dir, "manifest.pending")
    save(pending, manifest)
    owners[dir].pending = pending
end

function store.publish(dir)
    local owner = owners[dir]
    replace(owner.pending, path.join(dir, "manifest.txt"))
    owner.pending = nil
end

return store
