-- Which function calls which, in all Rust files of a commit. Treesitter does not know the type of a value, so this is
-- a good guess, from the types that are written at fields and parameters. A call that could mean anything is left out.
-- Runs in an nvim of its own (see M.index), a big project takes seconds.
local M = {}

local QUERY = [[
  (function_item name: (identifier) @name) @fn
  (function_signature_item name: (identifier) @name) @signature
  (impl_item trait: (_)? @trait type: (_) @owner) @scope
  (trait_item name: (_) @owner) @scope
  (mod_item name: (_) @module) @scope
  (call_expression function: (_) @call)
  (token_tree (identifier) @macro_call . (token_tree))
  (field_declaration name: (_) @field type: (_) @type)
  (parameter pattern: (_) @parameter type: (_) @type)
  (let_declaration pattern: (identifier) @parameter value: (_) @value)
  (struct_item name: (_) @name) @other
  (enum_item name: (_) @name) @other
  (union_item name: (_) @name) @other
  (trait_item name: (_) @name) @other
  (type_item name: (_) @name) @other
  (const_item name: (_) @name) @other
  (static_item name: (_) @name) @other
  (macro_definition name: (_) @name) @other
]]

-- Methods of the standard library and tokio: without a known type a call is one of those
local STD = {}
for name in ([[abort all and_then any append as_mut as_ref as_str borrow borrow_mut chain clear clone cloned cmp collect
  connect contains contains_key copied count drain elapsed entry enumerate eq err expect extend filter filter_map find
  finish first flat_map flatten flush fmt fold for_each from get get_mut get_or_insert_with id insert into into_iter
  is_empty is_none is_some iter iter_mut join keys kind last len load lock map map_err max merge min name next notify now ok ok_or
  or_default or_else or_insert parse peek pop position push push_str read record recv register remove replace reset resize retain rev run
  send skip sort spawn split start state status stop store sum swap take then to_owned to_string to_vec try_from
  try_into try_recv try_send unwrap unwrap_or unwrap_or_default update values wait wake with_label_values write zip]]):gmatch("%S+") do
  STD[name] = true
end

---@param node_text string a type: `Arc<Mutex<Books>>`
---@return string[] the names in it that may be a type of the project
local function type_names(node_text)
  local names = {}
  for name in node_text:gmatch("%u[%w_]+") do
    names[#names + 1] = name
  end
  return names
end

---@param node_text string as written before the "(": `a.b.send`, `Self::new`, `parse::<u8>`
---@return { name: string, of: string?, method: boolean? }?
local function callee(node_text)
  local text = node_text:gsub("::%b<>", ""):gsub("%s+", "")
  local receiver, method = text:match("^(.*)%.([%w_]+)$")
  if method then
    return { name = method, method = true, of = receiver == "self" and "Self" or nil, on = receiver:gsub("%b()", ""):gsub("%b[]", ""):gsub("%?", "") }
  end
  local of, name = text:match("([%w_]+)::([%w_]+)$")
  if of then
    return { name = name, of = of }
  end
  name = text:match("^([%w_]+)$")
  return name and { name = name } or nil
end

---Whether a file is only for tests
function M.is_test(path)
  return path:find("tests?/") ~= nil or path:find("testkit") ~= nil or path:find("tests?%.rs$") ~= nil
end

---@param source string
---@return table[] functions: name, owner, trait, first, last, named (lines from 1; the last is the one with the name), test, calls
---@return table<string, string[]> fields the types that are written at the fields of the structs
---@return table[] others structs, constants and the like: kind, name, owner, first, last, test
function M.functions(source)
  local query = vim.treesitter.query.parse("rust", QUERY)
  local root = vim.treesitter.get_string_parser(source, "rust"):parse()[1]:root()
  local text = function(node) return vim.treesitter.get_node_text(node, source) end
  local found, scopes, calls, fields, parameters, others = {}, {}, {}, {}, {}, {}
  for _, match in query:iter_matches(root, source, 0, -1) do
    local at = {}
    for id, nodes in pairs(match) do
      at[query.captures[id]] = nodes[1]
    end
    local whole = at.fn or at.scope or at.other
    if whole then
      local first, _, last = whole:range()
      local entry = { first = first + 1, last = last + 1 }
      if at.fn or at.other then
        entry.name = text(at.name)
        if at.fn then
          entry.calls, entry.named = {}, at.name:range() + 1
        else
          entry.kind = whole:type() == "macro_definition" and "macro_rules!" or whole:type():match("^%a+")
        end
        local before = whole:prev_named_sibling()
        while before and (before:type() == "attribute_item" or before:type() == "line_comment") do
          entry.test = entry.test or before:type() == "attribute_item" and text(before):find("test") ~= nil
          entry.first = before:range() + 1
          before = before:prev_named_sibling()
        end
        table.insert(at.fn and found or others, entry)
      else
        entry.owner = at.owner and text(at.owner):gsub("%b<>", ""):match("([%w_]+)%s*$")
        entry.trait = at.trait and text(at.trait):gsub("%b<>", ""):match("([%w_]+)%s*$")
        entry.test = at.module and text(at.module):find("^tests?$") ~= nil
        scopes[#scopes + 1] = entry
      end
    elseif at.type or at.value then
      local name = text(at.field or at.parameter):match("([%w_]+)$")
      -- `let books = Books::new(…)…`: likely Books
      local types = at.type and type_names(text(at.type)) or { text(at.value):sub(1, 200):match("^[%l%d_:]*(%u[%w_]+)[%w_:<>, ]*::%l[%w_]*%(") }
      if name and #types > 0 then
        table.insert(at.field and fields or parameters, { name = name, types = types, line = (at.type or at.value):range() + 1 })
      end
    elseif at.call or at.macro_call then
      local node = at.call or at.macro_call
      local call = callee(text(node))
      if at.macro_call then -- in a macro there are only words: look at what is before this one
        local dot = node:prev_sibling()
        local of = dot and dot:prev_sibling()
        if dot and text(dot) == "." then
          call.method, call.of, call.on = true, of and text(of) == "self" and "Self" or nil, of and text(of) or ""
        elseif dot and text(dot) == "::" then
          call.of = of and text(of)
        end
      end
      if call then
        local _, _, last = node:range()
        call.line = last + 1
        calls[#calls + 1] = call
      end
    end
  end
  local function inside(list, line)
    local best
    for _, entry in ipairs(list) do
      if entry.first <= line and line <= entry.last and (not best or entry.first >= best.first) then
        best = entry
      end
    end
    return best
  end
  others = vim.tbl_filter(function(other)
    return not inside(found, other.first)
  end, others)
  for _, fn in ipairs(vim.list_extend(vim.list_slice(found), others)) do
    for _, scope in ipairs(scopes) do
      if scope.first <= fn.first and fn.last <= scope.last then
        if fn.kind ~= "trait" then -- it is a scope itself
          fn.owner, fn.trait = scope.owner or fn.owner, scope.trait or fn.trait
        end
        fn.test = fn.test or scope.test
      end
    end
  end
  for _, parameter in ipairs(parameters) do
    local fn = inside(found, parameter.line)
    if fn then
      fn.types = fn.types or {}
      fn.types[parameter.name] = parameter.types
    end
  end
  for _, call in ipairs(calls) do
    local fn = inside(found, call.line)
    if fn then
      table.insert(fn.calls, call)
    end
  end
  return found, fields, others
end

local function crate(path)
  return path:match("^(.*)/src/") or path:match("^(.-)/") or ""
end

---Only the candidates that are nearest: same file, else same crate, else all
local function nearest(candidates, from)
  for _, near in ipairs({ function(fn) return fn.path == from.path end, function(fn) return crate(fn.path) == crate(from.path) end }) do
    local close = vim.tbl_filter(near, candidates)
    if #close > 0 then
      return close
    end
  end
  return candidates
end

local MANY = 3 -- a name with more places than that says nothing

---The types of what a method is called on, if they are written somewhere: of `self.books.lock()` those of `books`
---@param fields table<string, table<string, string[]>> by file, then name; "" has those of all files
local function types_of(call, fn, fields)
  local made = call.on:match("^[%l%d_:]*(%u[%w_]+)::%l[%w_]*$") -- `Books::new(…).run()`
  if made then
    return { made == "Self" and fn.owner or made }
  end
  local words = {}
  for word in call.on:gmatch("[%w_]+") do
    table.insert(words, 1, word)
  end
  for i, word in ipairs(words) do
    local is_field = i < #words
    local types = not is_field and fn.types and fn.types[word] or is_field and ((fields[fn.path] or {})[word] or fields[""][word])
    if types then
      return types
    end
  end
end

---Turns the names in `calls` into `to`: { [1]: index of the function, [2]: line }[]
---@param all table[] functions of all files, with `path`
---@param fields table<string, table[]> by file, see M.functions
function M.link(all, fields)
  local known = { [""] = {} }
  for path, list in pairs(fields) do
    known[path] = {}
    for _, field in ipairs(list) do
      for _, at in ipairs({ known[path], known[""] }) do
        at[field.name] = vim.list_extend(at[field.name] or {}, field.types)
      end
    end
  end
  local by_name = {}
  for i, fn in ipairs(all) do
    fn.i = i
    by_name[fn.name] = by_name[fn.name] or {}
    table.insert(by_name[fn.name], fn)
  end
  for _, fn in ipairs(all) do
    fn.to = {}
    local seen = {}
    for _, call in ipairs(fn.calls) do
      local of = call.of == "Self" and fn.owner or call.of
      local is_type = of and of:match("^%u")
      local types = call.method and not of and types_of(call, fn, known)
      local candidates = vim.tbl_filter(function(other)
        if other.test and not fn.test then
          return false
        elseif is_type then
          return other.owner == of or other.trait == of
        elseif types then
          return vim.tbl_contains(types, other.owner) or vim.tbl_contains(types, other.trait)
        elseif call.method then
          return other.owner ~= nil and not STD[call.name]
        elseif of and of ~= "self" and of ~= "super" and of ~= "crate" then -- a module
          return not other.owner and (other.path:find("/" .. of .. "%.rs$") or other.path:find("/" .. of .. "/") or other.path:gsub("-", "_"):find(of .. "/src/")) ~= nil
        end
        return not other.owner
      end, by_name[call.name] or {})
      local sure = is_type or types
      if sure then
        local own = {}
        for _, owner in ipairs(vim.list.unique(is_type and { of } or vim.list_extend({}, types))) do
          vim.list_extend(own, nearest(vim.tbl_filter(function(other) -- other crates may have a type with the same name
            return other.owner == owner
          end, candidates), fn))
          vim.list_extend(own, vim.tbl_filter(function(other) -- a trait: any type that has it
            return other.trait == owner and other.owner ~= owner
          end, candidates))
        end
        candidates = own
      else
        candidates = nearest(candidates, fn)
      end
      for _, other in ipairs((sure or #candidates <= MANY) and candidates or {}) do
        if other ~= fn and not seen[other.i] then
          seen[other.i] = true
          table.insert(fn.to, { other.i, call.line })
        end
      end
    end
    fn.calls, fn.types = nil, nil
  end
  return all
end

return M
