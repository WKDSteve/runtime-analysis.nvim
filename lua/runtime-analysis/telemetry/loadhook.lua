---@module 'runtime-analysis.telemetry.loadhook'
--- Wrap a module the moment it is loaded, not some time later.
---
--- Wrapping after the fact misses two things: a consumer that already copied a function into a `local`, and every
--- call made before. A searcher placed right behind `package.preload` sees each load of a watched prefix first: it
--- asks the searchers behind it (lazy.nvim's, `vim.loader`, the plain path searchers) for the loader, and hands the
--- result to the watcher before `require` returns it to anybody.
---
--- What it does not do: it never loads a module nobody asked for, never touches a prefix nobody watches, and a
--- failing watcher never fails the `require`. An error of the module itself reaches the caller unchanged; its stack
--- trace has one frame of this file more.

local M = {}

---@type table<string, fun(name: string, value: any): any> prefix -> watcher
local watchers = {}
--- True while a watcher runs: what the watcher itself requires is loaded as usual (and caught by a later look).
local busy = false
--- Names being looked up, so that a searcher behind that calls `require` cannot send us in a circle.
local looking = {} ---@type table<string, true>

local searchers = package.loaders -- LuaJIT (Neovim): the list is `loaders`, not `searchers`

---@param name string
---@return (fun(name: string, value: any): any)?
local function watcher_of(name)
  for prefix, watcher in pairs(watchers) do
    if name == prefix or name:sub(1, #prefix + 1) == prefix .. "." then
      return watcher
    end
  end
  return nil
end

---@param name string
---@param value any What the module's loader returned.
---@param watcher fun(name: string, value: any): any
---@return any value
local function hand_over(name, value, watcher)
  -- a fast event must not reach the editor API; the module is picked up by a later look
  if vim.in_fast_event() then
    return value
  end
  local module = value
  if module == nil then
    module = package.loaded[name]
  end
  if type(module) ~= "table" and type(module) ~= "function" then
    return value
  end
  busy = true
  local ok, replacement = pcall(watcher, name, module)
  busy = false
  if ok and replacement ~= nil then
    return replacement
  end
  return value
end

local function searcher(name)
  if busy or looking[name] or type(name) ~= "string" then
    return nil
  end
  local watcher = watcher_of(name)
  if not watcher then
    return nil
  end

  looking[name] = true
  local loader, extra
  local behind = false
  for _, other in ipairs(searchers) do
    if other == M.searcher then
      behind = true
    elseif behind then
      local ok, found, more = pcall(other, name)
      if not ok then
        looking[name] = nil
        error(found, 0)
      end
      if type(found) == "function" then
        loader, extra = found, more
        break
      end
    end
  end
  looking[name] = nil

  if not loader then
    return nil -- the searchers behind say why, as they always do
  end
  return function(...)
    return hand_over(name, loader(...), watcher)
  end, extra
end

M.searcher = searcher

---Put the searcher right behind `package.preload`. Again after somebody else took that place (`vim.loader.enable()`).
function M.install()
  if searchers[2] == searcher then
    return
  end
  for i = #searchers, 1, -1 do
    if searchers[i] == searcher then
      table.remove(searchers, i)
    end
  end
  table.insert(searchers, 2, searcher)
end

---@param prefix string
---@param watcher fun(name: string, value: any): any Returns a replacement for the module, or nil to keep it.
function M.watch(prefix, watcher)
  if type(prefix) ~= "string" or prefix == "" then
    return
  end
  watchers[prefix] = watcher
  M.install()
end

---Forget every watcher and take the searcher out.
function M.clear()
  watchers = {}
  for i = #searchers, 1, -1 do
    if searchers[i] == searcher then
      table.remove(searchers, i)
    end
  end
end

return M
