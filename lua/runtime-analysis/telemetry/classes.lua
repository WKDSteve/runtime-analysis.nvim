---@module 'runtime-analysis.telemetry.classes'
--- Methods of objects, counted per class, never per instance. Opt-in: the caller names the factory functions of a
--- module (`wrap_opts.factories`), and what a factory returns is what gets measured:
---
---   * an object whose metatable has an `__index` table: the methods in that table are wrapped once, for all
---     instances (`<module>:<Class>.<method>`);
---   * a table of fresh closures (`{ call, cancel }`): each instance's fields are replaced by counters under one
---     key per class (counting only);
---   * a function: it is counted as `<module>.<factory>()`.
---
--- Names follow docmap.nvim (`docmap.core.classes`), so that `<module>#<class>` joins its map: a prototype is
--- `---@class Name` above its table, else the variable; an object is the factory's `---@return Name` (a dotted one),
--- else the factory as declared (`M.new`); `module` is the require name of the file the table or factory is in.
--- Not read: docmap's `-- docmap: class|table` override, which changes what docmap lists, not the names. An object with a locked metatable (`__metatable`) is left alone,
--- and no key is ever added to an object.

local M = {}

--- A factory that builds a new prototype on every call would otherwise be wrapped without end.
local MAX_PROTOTYPES = 16

---@type table<string, string[]> source -> lines
local sources = {}

---The `require` name of a file: what follows a `lua/` folder. A path can hold that twice (`lua/lib/lua/memo`): the
---name the module is loaded under wins, else the outermost.
---@param path string
---@return string|nil
local function module_of(path)
  local rest = "/" .. path:gsub("\\", "/")
  local first
  while true do
    local at = rest:find("/lua/", 1, true)
    if not at then
      return first
    end
    local name = rest:sub(at + 5):gsub("%.lua$", ""):gsub("/init$", ""):gsub("/", ".")
    first = first or name
    if package.loaded[name] ~= nil then
      return name
    end
    rest = rest:sub(at + 4)
  end
end

---@param fn function
---@return string[]|nil lines, integer linedefined, string|nil module
local function source_of(fn)
  local info = debug.getinfo(fn, "S")
  if not info or info.what ~= "Lua" or info.source:sub(1, 1) ~= "@" then
    return nil, 0
  end
  local path = info.source:sub(2)
  if sources[path] == nil then
    local file = io.open(path, "r")
    if not file then
      return nil, 0
    end
    local lines = {}
    for line in file:lines() do
      lines[#lines + 1] = line
    end
    file:close()
    sources[path] = lines
  end
  local module = module_of(path)
  return sources[path], info.linedefined, module
end

---What the doc block that ends right above line `at` says, read like docmap reads it: the last `---@class`, the
---first `---@return` whose name has a dot.
---@param lines string[]
---@param at integer
---@return string|nil class, string|nil returns
local function annotations(lines, at)
  local class, returns
  local i = at - 1
  while i > 0 and lines[i]:match("^%s*%-%-") do
    local rest = lines[i]:match("^%s*%-%-%-@class%s+(.*)$")
    if rest and not class then
      class = rest:gsub("^%b()%s*", ""):match("^[%a_][%w_%.%-]*")
    end
    local ret = lines[i]:match("^%s*%-%-%-@return%s+([%a_][%w_%.%-]*)")
    if ret and ret:find(".", 1, true) then
      returns = ret -- going up: the topmost one stays
    end
    i = i - 1
  end
  return class, returns
end

---@param method function One method of the prototype: its source names the variable the prototype is.
---@return string|nil class, string|nil variable, string|nil module
local function prototype_class(method)
  local lines, at, module = source_of(method)
  local text = lines and lines[at]
  if not lines or not text then
    return nil, nil, module
  end
  local var = text:match("function%s+([%a_][%w_]*)[%.:]")
    or text:match("([%a_][%w_]*)%.[%a_][%w_]*%s*=")
  if not var then
    return nil, nil, module
  end
  for i = at, 1, -1 do
    if lines[i]:match("^%s*local%s+" .. var .. "%s*=") or lines[i]:match("^" .. var .. "%s*=") then
      return (annotations(lines, i)), var, module
    end
  end
  return nil, var, module
end

---@param fn function
---@return "method"|"static"
local function role_of(fn)
  return debug.getlocal(fn, 1) == "self" and "method" or "static"
end

---@class RA.Telemetry.Classes.Host
---@field method fun(proto: table, name: string, key: string) # wrap a prototype method like any function
---@field count fun(key: string)                              # one call of a closure
---@field made fun(key: string)                               # one instance, on the factory's key
---@field meta fun(key: string, class: string, role: string, module: string)
---@field counted table<function, true> # counting layers already made, shared by all factories of one instance

---A handler for what one factory returns.
---@param host RA.Telemetry.Classes.Host
---@param factory { key: string, name: string, module_id: string, module_key: string, fn: function }
---@return fun(value: any): any
function M.handler(host, factory)
  local lines, at, module = source_of(factory.fn)
  module = module or factory.module_id
  local returned, declared
  if lines then
    local _
    _, returned = annotations(lines, at)
    declared = lines[at]:match("function%s+([%a_][%w_%.:]*)%s*%(")
  end
  -- what docmap calls an object of this factory
  local object_name = returned or declared or factory.name
  local seen = setmetatable({}, { __mode = "k" }) ---@type table<table, true>
  local prototypes = 0
  -- shared: a factory built on a factory (`new_with_counter` calls `new`) hands the same object through twice
  local counted = host.counted

  host.meta(factory.key, object_name, "constructor", module)

  local function counter(key, fn)
    local function count(...)
      host.count(key)
      return fn(...)
    end
    counted[count] = true
    return count
  end

  local function wrap_prototype(proto)
    local class, var, home
    for name, fn in next, proto do
      if type(name) == "string" and type(fn) == "function" and name:sub(1, 2) ~= "__" then
        if not var then
          class, var, home = prototype_class(fn)
        end
      end
    end
    local label = class or var or object_name
    -- the constructor builds this class: say so under its name
    host.meta(factory.key, label, "constructor", home or module)
    for name, fn in next, proto do
      if type(name) == "string" and type(fn) == "function" and name:sub(1, 2) ~= "__" then
        local key = ("%s:%s.%s"):format(factory.module_key, label, name)
        host.meta(key, label, role_of(fn), home or module)
        host.method(proto, name, key)
      end
    end
  end

  local function wrap_closures(object)
    local label = object_name
    for name, fn in next, object do
      if type(name) == "string" and type(fn) == "function" and not counted[fn] then
        local key = ("%s:%s.%s"):format(factory.module_key, label, name)
        host.meta(key, label, role_of(fn), module)
        rawset(object, name, counter(key, fn))
      end
    end
  end

  return function(value)
    if type(value) == "function" then
      host.made(factory.key)
      if counted[value] then
        return value -- another factory's function, handed on: it has its layer
      end
      local key = ("%s.%s()"):format(factory.module_key, factory.name)
      host.meta(key, object_name, "static", module)
      return counter(key, value)
    end
    if type(value) ~= "table" then
      return value
    end
    host.made(factory.key)
    local mt = debug.getmetatable(value)
    if mt and rawget(mt, "__metatable") ~= nil then
      return value
    end
    local proto = mt and rawget(mt, "__index")
    if type(proto) == "table" then
      if not seen[proto] and prototypes < MAX_PROTOTYPES then
        seen[proto] = true
        prototypes = prototypes + 1
        wrap_prototype(proto)
      end
    else
      wrap_closures(value)
    end
    return value
  end
end

return M
