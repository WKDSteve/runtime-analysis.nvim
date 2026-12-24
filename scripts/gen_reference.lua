-- scripts/gen_reference.lua -- docs/REFERENCE.md from the LuaCATS annotations.
--
--   nvim -n -i NONE --headless -u NONE -l scripts/gen_reference.lua           # write the file
--   nvim -n -i NONE --headless -u NONE -l scripts/gen_reference.lua --check   # exit 1 if it is stale
--
-- TESTS/reference_spec.lua renders the same text and compares it with the
-- committed file, so the suite is red when annotations and reference disagree.
--
-- What it reads: the `---` block above every `function M.name(` of the public
-- modules, every `---@class` / `---@alias` under lua/, and the values of
-- config/DEFAULTS.lua. It needs neither lua-language-server nor docmap.nvim:
-- the output is the same bytes on every machine, whatever is installed there.

local M = {}

local OUT = "docs/REFERENCE.md"

--- The modules that are API. What is not listed here is internal (docs/api.md).
local MODULES = {
  { "runtime-analysis", "lua/runtime-analysis/init.lua" },
  { "runtime-analysis.startup", "lua/runtime-analysis/startup/init.lua" },
  { "runtime-analysis.startup.profile", "lua/runtime-analysis/startup/profile.lua" },
  { "runtime-analysis.loaded", "lua/runtime-analysis/loaded.lua" },
  { "runtime-analysis.bench", "lua/runtime-analysis/bench.lua" },
  { "runtime-analysis.statusline", "lua/runtime-analysis/statusline.lua" },
  { "runtime-analysis.telemetry", "lua/runtime-analysis/telemetry/init.lua" },
}

--- The class of `setup(opts)`.
local SETUP_CLASS = "RA.SetupOpts"

--- Keys `setup()` accepts that have no default (their absence means "off").
local NO_DEFAULT = { telemetry = true }

-- ---------------------------------------------------------------------------
-- Parsing
-- ---------------------------------------------------------------------------

local function read_lines(path)
  local f = assert(io.open(path, "rb"))
  local text = f:read("*a")
  f:close()
  return vim.split((text:gsub("\r\n", "\n")), "\n", { plain = true })
end

--- Split `type description`. A space ends the type only outside brackets and
--- only when it is not part of it (`fun(): integer`, `a | b`, `x, y`).
---@param s string
---@return string type, string desc
local function split_type(s)
  local depth = 0
  for i = 1, #s do
    local c = s:sub(i, i)
    if c:match("[%(%[{<]") then
      depth = depth + 1
    elseif c:match("[%)%]}>]") then
      depth = depth - 1
    elseif c == " " and depth <= 0 then
      local before = s:sub(1, i - 1):match("(%S)%s*$")
      local after = s:sub(i + 1):match("^%s*(%S)")
      if not (before == ":" or before == "," or before == "|" or after == "|") then
        local desc = s:sub(i + 1):gsub("^%s+", "")
        return s:sub(1, i - 1), (desc:gsub("^#%s*", ""))
      end
    end
  end
  return s, ""
end

--- `rest` of a `---@param` / `---@field` line.
local function parse_named(rest)
  local name, tail = rest:match("^(%S+)%s*(.*)$")
  local type_, desc = split_type(tail or "")
  local optional = name:sub(-1) == "?" or type_:sub(-1) == "?"
  return {
    name = (name:gsub("%?$", "")),
    type = (type_:gsub("%?$", "")),
    optional = optional,
    desc = desc,
  }
end

--- A doc block (the lines without their `---`) of a function.
local function parse_function_block(block)
  local out = { prose = {}, params = {}, returns = {}, internal = false }
  local last = nil
  for _, line in ipairs(block) do
    local tag, rest = line:match("^%s*@([%a_]+)%s*(.*)$")
    if tag == "param" then
      last = parse_named(rest)
      out.params[#out.params + 1] = last
    elseif tag == "return" then
      local type_, desc = split_type(rest)
      last = { type = type_, desc = desc }
      -- `<type> name # text` as LuaLS reads it: the first word is the name,
      -- unless a `#` says the description starts right after the type.
      if not vim.trim(rest:sub(#type_ + 1)):match("^#") then
        local name, tail = desc:match("^([%a_][%w_]*)(.*)$")
        if name and (tail == "" or tail:match("^%s")) then
          last.name, last.desc = name, (vim.trim(tail):gsub("^#%s*", ""))
        end
      end
      out.returns[#out.returns + 1] = last
    elseif tag then
      last = nil
      if tag == "internal" or tag == "private" then
        out.internal = true
      end
    elseif last then
      -- a continuation line of the tag above
      local more = vim.trim(line)
      if more ~= "" then
        last.desc = last.desc == "" and more or (last.desc .. " " .. more)
      end
    else
      out.prose[#out.prose + 1] = (line:gsub("^ ", ""))
    end
  end
  return out
end

--- The `---` block that ends right above line `i`.
local function block_above(lines, i)
  local block = {}
  local j = i - 1
  while j >= 1 and lines[j]:match("^%s*%-%-%-") do
    table.insert(block, 1, (lines[j]:gsub("^%s*%-%-%-", "")))
    j = j - 1
  end
  return block
end

--- `M.name = other` under a `---@type fun(...)`: a public function too.
local function parse_exported(block)
  local doc = parse_function_block(block)
  for _, line in ipairs(block) do
    local type_ = line:match("^%s*@type%s+(fun%(.*)$")
    if type_ then
      return (split_type(type_)), doc
    end
  end
end

--- Public functions of one module file.
local function parse_module(path)
  local lines = read_lines(path)
  local out = {}
  for i, line in ipairs(lines) do
    local sep, name = line:match("^function M([%.:])([%w_]+)%s*%(")
    if not name then
      sep, name = ".", line:match("^M%.([%w_]+)%s*=%s*function%s*%(")
    end
    if name and name:sub(1, 1) ~= "_" then
      local head, j = line, i
      while not head:find(")", 1, true) do
        j = j + 1
        head = head .. " " .. vim.trim(lines[j])
      end
      local args = vim.trim(head:match("%((.-)%)"))
      local doc = parse_function_block(block_above(lines, i))
      if not doc.internal then
        out[#out + 1] = { name = name, sep = sep, args = args, doc = doc }
      end
    end
    local alias = not name and line:match("^M%.([%w_]+)%s*=")
    if alias and alias:sub(1, 1) ~= "_" then
      local type_, doc = parse_exported(block_above(lines, i))
      if type_ and not doc.internal then
        out[#out + 1] = { name = alias, sep = ".", type = type_, doc = doc }
      end
    end
  end
  return out
end

--- Every `---@class` and `---@alias` of one file, added to `types`.
local function parse_types(path, types)
  local prose, current = {}, nil
  local function add(name, entry)
    assert(not types[name], ("gen_reference: %s is declared twice (%s)"):format(name, path))
    types[name] = entry
  end
  for _, raw in ipairs(read_lines(path)) do
    local line = raw:match("^%s*%-%-%-(.*)$")
    if not line then
      prose, current = {}, nil
    else
      local tag, rest = line:match("^%s*@([%a_]+)%s*(.*)$")
      if tag == "class" then
        rest = rest:gsub("^%([%a_]+%)%s*", "")
        local name, parents = rest:match("^([%w_%.]+)%s*:?%s*(.*)$")
        current = { kind = "class", parents = parents, prose = prose, fields = {} }
        add(name, current)
        prose = {}
      elseif tag == "alias" then
        local name, value = rest:match("^([%w_%.]+)%s*(.*)$")
        current = { kind = "alias", value = value, prose = prose, fields = {} }
        add(name, current)
        prose = {}
      elseif tag == "field" and current then
        local visibility, tail = rest:match("^(%a+)%s+(.*)$")
        local hidden = visibility == "private" or visibility == "protected"
        if hidden or visibility == "public" then
          rest = tail
        end
        local field = parse_named(rest)
        if #prose > 0 then
          local above = vim.trim(table.concat(prose, " "))
          field.desc = field.desc == "" and above or (above .. " " .. field.desc)
          prose = {}
        end
        if not hidden and field.name:sub(1, 1) ~= "_" then
          current.fields[#current.fields + 1] = field
        end
      elseif not tag then
        local alt = line:match("^%s*|%s*(.*)$")
        if alt and current and current.kind == "alias" then
          current.value = (current.value == "" and "" or current.value .. " | ") .. alt
        else
          prose[#prose + 1] = (line:gsub("^ ", ""))
        end
      else
        prose = {}
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- Rendering
-- ---------------------------------------------------------------------------

--- `<ns>` in prose would be read as an HTML tag; inside code it stays.
local function escape(s)
  local parts = vim.split(s, "`", { plain = true })
  for i = 1, #parts, 2 do
    parts[i] = parts[i]:gsub("<", "&lt;")
  end
  return table.concat(parts, "`")
end

--- Description lines of a block, without leading and trailing blank ones.
local function add_prose(out, prose)
  local first, last = 1, #prose
  while first <= last and vim.trim(prose[first]) == "" do
    first = first + 1
  end
  while last >= first and vim.trim(prose[last]) == "" do
    last = last - 1
  end
  if first > last then
    return
  end
  local fenced = false
  for i = first, last do
    local line = (prose[i]:gsub("%s+$", ""))
    if line:match("^%s*```") then
      fenced = not fenced
      out[#out + 1] = line
    else
      out[#out + 1] = fenced and line or escape(line)
    end
  end
  out[#out + 1] = ""
end

local function item(name, type_, optional, desc)
  local s = "- "
  if name then
    s = s .. ("`%s%s` "):format(name, optional and "?" or "")
  end
  if type_ ~= "" then
    s = s .. ("`%s`"):format(type_)
  end
  if desc ~= "" then
    s = s .. " — " .. escape(desc)
  end
  return (s:gsub("%s+$", ""))
end

--- Type names of this plugin mentioned in a type expression.
local function mentioned(s, into)
  for name in s:gmatch("%f[%w_](RA%.[%w_%.]*[%w_])") do
    into[#into + 1] = name
  end
end

--- Every type reachable from the public signatures, sorted.
local function reachable(types, seeds)
  local seen, queue = {}, seeds
  local i = 1
  while i <= #queue do
    local name = queue[i]
    i = i + 1
    if not seen[name] then
      local t = assert(types[name], "gen_reference: type " .. name .. " is used but not declared")
      seen[name] = true
      mentioned(t.parents or "", queue)
      mentioned(t.value or "", queue)
      for _, f in ipairs(t.fields) do
        mentioned(f.type, queue)
      end
    end
  end
  local names = vim.tbl_keys(seen)
  table.sort(names)
  return names
end

local function render_options(out, root, types)
  local defaults = dofile(root .. "/lua/runtime-analysis/config/DEFAULTS.lua").DEFAULTS
  local class = assert(types[SETUP_CLASS], "gen_reference: no ---@class " .. SETUP_CLASS)
  local declared = {}
  out[#out + 1] = "## Options of `setup()`"
  out[#out + 1] = ""
  for _, f in ipairs(class.fields) do
    declared[f.name] = true
    assert(
      defaults[f.name] ~= nil or NO_DEFAULT[f.name],
      ("gen_reference: %s.%s has no default in DEFAULTS.lua"):format(SETUP_CLASS, f.name)
    )
    out[#out + 1] = ("### `%s`"):format(f.name)
    out[#out + 1] = ""
    out[#out + 1] = ("- Type: `%s`"):format(f.type)
    if defaults[f.name] == nil then
      out[#out + 1] = "- Default: none (absent)"
    else
      local value = vim.inspect(defaults[f.name], { newline = " ", indent = "" })
      out[#out + 1] = ("- Default: `%s`"):format(value)
    end
    out[#out + 1] = ""
    add_prose(out, { f.desc })
  end
  local keys = vim.tbl_keys(defaults)
  table.sort(keys)
  for _, key in ipairs(keys) do
    assert(declared[key], ("gen_reference: option %s is missing in %s"):format(key, SETUP_CLASS))
  end
end

---@param root string repository root
---@return string text the whole of docs/REFERENCE.md
function M.render(root)
  local types = {}
  local files = vim.fn.glob(root .. "/lua/runtime-analysis/**/*.lua", true, true)
  for i, path in ipairs(files) do
    files[i] = (path:gsub("\\", "/"))
  end
  table.sort(files)
  for _, path in ipairs(files) do
    parse_types(path, types)
  end

  local out = {
    "<!-- Generated by scripts/gen_reference.lua from the annotations. Do not edit. -->",
    "",
    "# Reference",
    "",
    "Options, public functions and types, generated from the annotations in the code.",
    "Concepts and how things work together are in [api.md](api.md) and",
    "[configuration.md](configuration.md).",
    "",
  }

  render_options(out, root, types)

  local seeds = { SETUP_CLASS }
  out[#out + 1] = "## Functions"
  out[#out + 1] = ""
  for _, module in ipairs(MODULES) do
    local name, rel = module[1], module[2]
    out[#out + 1] = ("### `%s`"):format(name)
    out[#out + 1] = ""
    out[#out + 1] = ("Source: [`%s`](../%s)"):format(rel, rel)
    out[#out + 1] = ""
    for _, fn in ipairs(parse_module(root .. "/" .. rel)) do
      local short = name:match("[^.]+$")
      local heading = fn.args and ("%s(%s)"):format(fn.name, fn.args) or fn.name
      out[#out + 1] = ("#### `%s%s%s`"):format(short, fn.sep, heading)
      out[#out + 1] = ""
      add_prose(out, fn.doc.prose)
      if fn.type then
        out[#out + 1] = ("Type: `%s`"):format(fn.type)
        out[#out + 1] = ""
        mentioned(fn.type, seeds)
      end
      if #fn.doc.params > 0 then
        out[#out + 1] = "Parameters:"
        out[#out + 1] = ""
        for _, p in ipairs(fn.doc.params) do
          out[#out + 1] = item(p.name, p.type, p.optional, p.desc)
          mentioned(p.type, seeds)
        end
        out[#out + 1] = ""
      end
      if #fn.doc.returns > 0 then
        out[#out + 1] = "Returns:"
        out[#out + 1] = ""
        for _, r in ipairs(fn.doc.returns) do
          out[#out + 1] = item(r.name, r.type, false, r.desc)
          mentioned(r.type, seeds)
        end
        out[#out + 1] = ""
      end
    end
  end

  out[#out + 1] = "## Types"
  out[#out + 1] = ""
  for _, name in ipairs(reachable(types, seeds)) do
    local t = types[name]
    out[#out + 1] = ("### `%s`"):format(name)
    out[#out + 1] = ""
    if t.kind == "alias" then
      out[#out + 1] = ("Alias of `%s`."):format(t.value)
      out[#out + 1] = ""
    elseif t.parents ~= "" then
      out[#out + 1] = ("Extends `%s`."):format(t.parents)
      out[#out + 1] = ""
    end
    add_prose(out, t.prose)
    if #t.fields > 0 then
      for _, f in ipairs(t.fields) do
        out[#out + 1] = item(f.name, f.type, f.optional, f.desc)
      end
      out[#out + 1] = ""
    end
  end

  while out[#out] == "" do
    out[#out] = nil
  end
  return table.concat(out, "\n") .. "\n"
end

---@param root string repository root
---@return boolean current whether the committed file matches the annotations
function M.is_current(root)
  local f = io.open(root .. "/" .. OUT, "rb")
  if not f then
    return false
  end
  local text = f:read("*a")
  f:close()
  return (text:gsub("\r\n", "\n")) == M.render(root)
end

-- Run as a script; `dofile` from the spec only takes the table.
-- The full path decides: started from inside scripts/, arg[0] is the bare file name.
local script = arg and arg[0] and vim.fn.fnamemodify(arg[0], ":p"):gsub("\\", "/")
if script and script:match("/scripts/gen_reference%.lua$") then
  local root = script:match("^(.*)/scripts/gen_reference%.lua$")
  if arg[1] == "--check" then
    if M.is_current(root) then
      io.stdout:write(OUT .. " is current\n")
    else
      io.stderr:write(OUT .. " is stale: run scripts/gen_reference.lua\n")
      vim.cmd("cq 1")
    end
  else
    local text = M.render(root)
    local f = assert(io.open(root .. "/" .. OUT, "wb"))
    f:write(text)
    f:close()
    io.stdout:write("wrote " .. OUT .. "\n")
  end
end

return M
