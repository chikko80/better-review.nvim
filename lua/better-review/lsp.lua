-- `gd`: asks the language server about a line of the review, on the real file in the review's folder.
local M = {}

local METHOD = "textDocument/definition"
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

---@param opts { path: string, line: integer, text: string, col: integer, still_here: (fun(): boolean), go: fun(spot: review.Spot), client: integer? }
---still_here: whether the cursor is where `gd` was pressed; go: shows the definition;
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
      local start = (location.targetSelectionRange or location.range).start
      local path = vim.uri_to_fname(location.targetUri or location.uri)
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

  local try
  local function answer(client, err, result)
    if this ~= latest then
      return
    end
    local locations = result and (vim.islist(result) and result or { result }) or {}
    if #locations == 1 then
      return show(client, locations[1])
    elseif #locations > 1 then
      if not opts.still_here() then
        return
      end
      return vim.ui.select(locations, {
        prompt = "Definitions",
        format_item = function(l)
          local range = l.targetSelectionRange or l.range
          return ("%s:%d"):format(vim.fs.basename(vim.uri_to_fname(l.targetUri or l.uri)), range.start.line + 1)
        end,
      }, function(choice)
        if choice then
          show(client, choice)
        end
      end)
    end
    -- While loading, servers answer "nothing" too: believe it once the server was idle for a moment
    local busy = next(client.progress.pending) ~= nil
    idle_since = not busy and (idle_since or vim.uv.now()) or nil
    if idle_since and vim.uv.now() - idle_since > 2000 then
      return vim.notify(err and "Language server: " .. err.message or "No definition found")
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
      client:request(METHOD, {
        textDocument = { uri = vim.uri_from_bufnr(buf) },
        position = {
          line = line - 1,
          character = vim.str_utfindex(opts.text, client.offset_encoding, opts.col, false),
        },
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
