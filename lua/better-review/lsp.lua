-- `gd`: asks the language server about a line of the review, on the real file in the review's folder.
local M = {}

local METHOD, USES = "textDocument/definition", "textDocument/references"
local GIVE_UP = 180000 -- a first rust-analyzer run on a big project takes minutes
local latest = 0

---The line of the file that says `text`, closest to `line`: the folder may have edits or other commits.
function M.find_line(lines, line, text)
  for distance = 0, math.max(#lines, line) do
    for _, candidate in ipairs({ line - distance, line + distance }) do
      if lines[candidate] == text then
        return candidate
      end
    end
  end
end

---Where the server says to go
---@return string path
---@return table range
local function place(location)
  return vim.uri_to_fname(location.targetUri or location.uri), location.targetSelectionRange or location.range
end

local function before(a, b)
  return a.line < b.line or a.line == b.line and a.character < b.character
end

---@param kind string what treesitter calls a part of the code
function M.is_import(kind)
  return kind:find("^import") ~= nil or kind:find("use_declaration$") ~= nil -- Python, TypeScript, Java … or Rust, PHP
end

---@return fun(path: string, line: integer, col: integer): boolean whether this place (line from 1, col from 0) is in an import,
---also one of several lines. It reads each file once. Always false if nvim has no parser for the language
function M.import_finder()
  local roots = {}
  return function(path, line, col)
    if roots[path] == nil then
      local ok, root = pcall(function()
        local lang = vim.treesitter.language.get_lang(vim.filetype.match({ filename = path }))
        return vim.treesitter.get_string_parser(table.concat(vim.fn.readfile(path), "\n"), lang):parse()[1]:root()
      end)
      roots[path] = ok and root
    end
    local node = roots[path] and roots[path]:named_descendant_for_range(line - 1, col, line - 1, col)
    while node do
      if M.is_import(node:type()) then
        return true
      end
      node = node:parent()
    end
    return false
  end
end

---The places that use something, one per line of code: first those in the review. Imports only if there is nothing else.
---@param about fun(path: string): string, boolean see M.definition
---@return { name: string, line: integer, code: string, in_review: boolean, location: table, file: string, pos: integer[] }[] file, pos: for the preview of snacks.nvim
local function uses_of(locations, about)
  local out, imports, files, seen, is_import = {}, {}, {}, {}, M.import_finder()
  for _, location in ipairs(locations) do
    local path, range = place(location)
    local line = range.start.line + 1
    if not files[path] then
      local ok, lines = pcall(vim.fn.readfile, path)
      local name, in_review = about(path)
      files[path] = { lines = ok and lines or {}, name = name, in_review = in_review }
    end
    local file, key = files[path], path .. ":" .. line
    if not seen[key] then
      seen[key] = true
      table.insert(is_import(path, line, range.start.character) and imports or out, {
        name = file.name, line = line, code = vim.trim(file.lines[line] or ""), in_review = file.in_review,
        location = location, file = path, pos = { line, range.start.character },
      })
    end
  end
  out = #out > 0 and out or imports
  table.sort(out, function(a, b)
    if a.in_review ~= b.in_review then
      return a.in_review
    elseif a.name ~= b.name then
      return a.name < b.name
    end
    return a.line < b.line
  end)
  return out
end

---vim.ui.select, with the cursor back where it was: closing a picker that was in insert mode moves it one to the left,
---and then it looks as if the user had moved on
local function select(items, opts, choose)
  local win, cursor = vim.api.nvim_get_current_win(), vim.api.nvim_win_get_cursor(0)
  vim.ui.select(items, opts, function(item)
    if vim.api.nvim_get_current_win() == win then
      pcall(vim.api.nvim_win_set_cursor, win, cursor) -- there may be fewer lines now
    end
    if item then
      choose(item)
    end
  end)
end

---@param go fun(location: table)
local function pick_use(uses, go)
  local any = uses[1].in_review
  select(uses, {
    prompt = ("%d uses%s"):format(#uses, any and " (● in this review)" or ""),
    format_item = function(use, with_colors) -- snacks.nvim takes parts too
      local out = { { any and (use.in_review and "● " or "  ") or "", "ReviewGreen" }, { ("%s:%d"):format(use.name, use.line), "ReviewPath" }, { "  " .. use.code } }
      return with_colors and out or table.concat(vim.tbl_map(function(part) return part[1] end, out))
    end,
    snacks = {
      preview = "file",
      layout = { preset = "vertical", hidden = {}, layout = { width = 0.8, height = 0.85 }, config = function() end }, -- config: it would make the list small
      win = { input = { keys = { ["<Esc>"] = { "cancel", mode = { "n", "i" } } } } }, -- else it takes two
    },
  }, function(use)
    go(use.location)
  end)
end

---Loads the file without showing it; this is what starts the language server. It is not listed: a session would
---bring it back, and start the language server again.
local function load(path)
  local buf = vim.fn.bufadd(path)
  -- The same file may be open in another nvim, which is fine for looking at it
  local swap = vim.api.nvim_create_autocmd("SwapExists", {
    callback = function()
      vim.v.swapchoice = "e"
    end,
  })
  local ok, err = pcall(vim.fn.bufload, buf)
  vim.api.nvim_del_autocmd(swap)
  if not ok then
    return nil, err
  end
  return buf
end

---@param opts { path: string, line: integer, text: string, col: integer, still_here: (fun(): boolean), go: fun(spot: review.Spot), about: (fun(path: string): string, boolean), client: integer? }
---still_here: whether the cursor is where `gd` was pressed; go: shows the definition;
---about: how to call a file, and whether the review has it;
---client: the language server that found this file. It may not start for it by itself: big files, files of a library
function M.definition(opts)
  latest = latest + 1
  local this, started = latest, vim.uv.now()
  local buf, load_err = load(opts.path)
  if not buf then
    return vim.notify(load_err, vim.log.levels.ERROR)
  end
  local line = M.find_line(vim.api.nvim_buf_get_lines(buf, 0, -1, false), opts.line, opts.text)
  if not line then
    return vim.notify("This line is not in " .. opts.path, vim.log.levels.WARN)
  end

  if opts.client and vim.lsp.get_client_by_id(opts.client) and #vim.lsp.get_clients({ bufnr = buf, method = METHOD }) == 0 then
    vim.lsp.buf_attach_client(buf, opts.client)
  end

  local told, idle_since = false, nil
  local function say_wait(why)
    if not told then
      told = true
      vim.notify(why .. ", will jump when it is ready")
    end
  end

  local function show(client, location)
    if opts.still_here() then
      local path, range = place(location)
      local start = range.start
      local ok, lines = pcall(vim.fn.readfile, path)
      local text = ok and lines[start.line + 1]
      if not text then
        return vim.notify("Cannot read " .. path, vim.log.levels.WARN)
      end
      opts.go({
        path = path, line = start.line + 1, lines = lines, client = client.id,
        col = vim.str_byteindex(text, client.offset_encoding, start.character, false),
      })
    elseif told then
      vim.notify("Language server is ready, press " .. require("better-review.keys").show("definition") .. " again")
    end
  end

  local method = METHOD
  local function character(client)
    return vim.str_utfindex(opts.text, client.offset_encoding, opts.col, false)
  end
  ---Whether the cursor is on this one already
  local function is_here(client, location)
    local path, range = place(location)
    local at = { line = line - 1, character = character(client) }
    return vim.uv.fs_realpath(path) == vim.uv.fs_realpath(opts.path)
      and not before(at, range.start) and not before(range["end"], at)
  end

  local try
  local function answer(client, err, result)
    if this ~= latest then
      return
    end
    local locations = result and (vim.islist(result) and result or { result }) or {}
    local others = vim.tbl_filter(function(location)
      return not is_here(client, location)
    end, locations)
    if method == METHOD and #locations > 0 and #others == 0 then
      method, idle_since = USES, nil
      return try()
    elseif method == USES then
      locations = others -- some servers name the definition too
    end
    if method == USES and #locations > 1 and opts.still_here() then
      local uses = uses_of(locations, opts.about)
      if #uses > 1 then
        return pick_use(uses, function(location)
          show(client, location)
        end)
      end
      locations = { uses[1].location }
    end
    if #locations == 1 then
      return show(client, locations[1])
    elseif #locations > 1 then
      if not opts.still_here() then
        return
      end
      return select(locations, {
        prompt = "Definitions",
        format_item = function(l)
          local path, range = place(l)
          return ("%s:%d"):format(vim.fs.basename(path), range.start.line + 1)
        end,
      }, function(choice)
        show(client, choice)
      end)
    end
    -- While loading, servers answer "nothing" too: believe it once the server was idle for a moment
    local busy = next(client.progress.pending) ~= nil
    idle_since = not busy and (idle_since or vim.uv.now()) or nil
    if idle_since and vim.uv.now() - idle_since > 2000 then
      return vim.notify(err and "Language server: " .. err.message or method == USES and "This is the definition, and nothing uses it" or "No definition found")
    end
    if busy then
      say_wait(client.name .. " is still loading")
    end
    vim.defer_fn(try, 300)
  end

  function try()
    if this ~= latest then
      return
    end
    local waited = vim.uv.now() - started
    local client = vim.lsp.get_clients({ bufnr = buf, method = METHOD })[1]
    if client then
      if waited > GIVE_UP then
        return vim.notify(client.name .. " did not get ready", vim.log.levels.WARN)
      end
      client:request(method, {
        textDocument = { uri = vim.uri_from_bufnr(buf) },
        position = { line = line - 1, character = character(client) },
        context = method == USES and { includeDeclaration = false } or nil,
      }, function(err, result)
        answer(client, err, result)
      end, buf)
    elseif waited > 20000 then
      vim.notify(("No language server for %s files"):format(vim.bo[buf].filetype), vim.log.levels.WARN)
    else
      say_wait("The language server is starting")
      vim.defer_fn(try, 200)
    end
  end
  try()
end

return M
