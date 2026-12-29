-- The tabs of the Rex terminal: what runs in them, showing one, and opening a merge request in the nvim of its project.
local git = require("better-review.git")
local run = require("better-review.run")
local M = {}
local SCRIPTS = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))))) .. "/rex/"

---@return boolean whether this nvim runs in Rex
function M.is_here()
  return vim.env.REX_BLOCK ~= nil and vim.fn.executable("rex") == 1
end

---@param cb fun(err: string?, sessions: { session_id: string, label: string? }[])
function M.sessions(cb)
  run({ "rex", "ls", "--json" }, { timeout = 5000 }, function(err, json)
    local ok, data = pcall(vim.json.decode, json)
    local list = ok and type(data) == "table" and data.sessions
    cb(err or not list and "Rex gave no list of its sessions" or nil, list or {})
  end)
end

---What runs in the foreground of each pane, in all sessions, in the order of the sidebar
---@param cb fun(err: string?, tabs: { session: string, block: string, window: string, pid: integer, name: string, cwd: string }[])
function M.tabs(cb)
  M.sessions(function(err, sessions)
    local tabs, waiting = {}, #sessions
    if waiting == 0 then
      return cb(err, tabs)
    end
    for i, session in ipairs(sessions) do -- a script only sees one session
      tabs[i] = {}
      run({ "rex", "do", "-s", session.session_id, SCRIPTS .. "tabs.lua" }, { timeout = 5000 }, function(failed, out)
        err = err or failed
        for block, window, pid, name, cwd in out:gmatch("([^\t\n]*)\t([^\t\n]*)\t(%d+)\t([^\t\n]*)\t([^\n]*)") do
          table.insert(tabs[i], { session = session.session_id, block = block, window = window, pid = tonumber(pid), name = name, cwd = cwd })
        end
        waiting = waiting - 1
        if waiting == 0 then
          tabs = vim.iter(tabs):flatten():totable()
          cb(#tabs == 0 and err or nil, tabs)
        end
      end)
    end
  end)
end

---@param cb fun(err: string?)
function M.show(session, window, cb)
  run({ "rex", "client", "ls", "--json" }, { timeout = 5000 }, function(_, json)
    local ok, data = pcall(vim.json.decode, json)
    local app = ok and vim.iter(data.clients or {}):find(function(client)
      -- Rex keeps a closed app in the list for a while, as "lost"
      return vim.tbl_get(client, "info", "kind") == "app" and client.connection_state ~= "lost"
    end)
    if not app then
      return cb("Rex does not say which window it has")
    end
    -- `rex focus` is not enough: each client has a tab of its own that it shows
    run({ "rex", "-C", app.client_id, "do", "session.select", "session_id=" .. session, "window_id=" .. window }, { timeout = 5000 }, cb)
  end)
end

---The nvim on the screen of a pane. Each one is asked: after `:restart` it is no child of the program in the pane anymore.
---@param block string
---@param cb fun(address: string?)
local function address_of(block, cb)
  local addresses = vim.fn.serverlist({ peer = true })
  local waiting, found = #addresses, false
  if waiting == 0 then
    return cb()
  end
  for _, address in ipairs(addresses) do
    run({ "nvim", "--server", address, "--remote-expr", "len(nvim_list_uis()) ? $REX_BLOCK : ''" }, { timeout = 3000 }, function(_, out)
      waiting = waiting - 1
      if found then
        return
      end
      found = vim.trim(out) == block
      if found or waiting == 0 then
        cb(found and address or nil)
      end
    end)
  end
end

---Opens a tab, types a line into its shell, and shows it
---@param behind boolean? does not show it
---@param session string? nil: the one this nvim is in
---@param cb fun(err: string?, opened: boolean?) after it is on the screen; opened: only showing it failed
function M.new_tab(session, cwd, input, cb, behind)
  local cmd = vim.list_extend({ "rex", "do" }, session and { "-s", session } or {})
  vim.list_extend(cmd, { SCRIPTS .. "new_tab.lua", "cwd=" .. cwd, "input=" .. input })
  run(cmd, { timeout = 5000 }, function(failed, out)
    local in_session, window = out:match("(session:%S+)%s+(window:%S+)")
    if failed or not window then
      return cb(failed or "Rex did not say which tab is the new one")
    elseif behind then
      return cb(nil, true)
    end
    -- shortcut: a fixed wait. Asked too early, the app does not know the new tab yet and shows an old one. Raise it if that happens
    vim.defer_fn(function()
      M.show(in_session, window, function(err)
        cb(err, true)
      end)
    end, 300)
  end)
end

---@param repo table
---@param cb fun(err: string?)
local function new_nvim(repo, iid, cb, behind)
  M.sessions(function(err, sessions)
    if err then
      return cb(err)
    end
    local wanted = vim.g.review_rex_session
    local session = wanted and vim.iter(sessions):find(function(other)
      return other.label == wanted
    end)
    if wanted and not session then
      return cb(("there is no Rex session named %s (vim.g.review_rex_session)"):format(wanted))
    end
    M.new_tab(session and session.session_id, repo.root, ("nvim '+Review %d'"):format(iid), cb, behind)
  end)
end

---The tab where nvim runs in a project: this one, if it is one of them
local function nvim_of(tabs, repo)
  local found
  for _, tab in ipairs(tabs) do
    if tab.name == "nvim" and git.is_same(git.repo(tab.cwd), repo) then
      if tab.block == vim.env.REX_BLOCK then
        return tab
      elseif not found or tab.cwd == repo.root and found.cwd ~= repo.root then -- rather the main checkout than a worktree
        found = tab
      end
    end
  end
  return found
end

---Until the nvim in a new tab answers, or for about 5 seconds
local function wait_for_nvim(repo, cb, tries)
  M.tabs(function(_, tabs)
    local tab = nvim_of(tabs, repo)
    local function again(address)
      if address or tries == 0 then
        return cb()
      end
      vim.defer_fn(function() wait_for_nvim(repo, cb, tries - 1) end, 300)
    end
    if tab then
      address_of(tab.block, again)
    else
      again()
    end
  end)
end

---Shows a merge request in the nvim that runs in its project, or in a new tab
---@param link string
---@param here fun() opens it in this nvim: it is the one of the project
---@param cb fun(err: string?) after it is on the screen, not after `here`
---@param behind boolean? only opens it there, and shows nothing
function M.open(repo, iid, link, here, cb, behind)
  M.tabs(function(err, tabs)
    if err then
      return cb(err)
    end
    local found = nvim_of(tabs, repo)
    if not found then
      return new_nvim(repo, iid, behind and function(failed)
        if failed then
          return cb(failed)
        end
        wait_for_nvim(repo, cb, 15) -- or the next one would open one more tab
      end or cb, behind)
    elseif found.block == vim.env.REX_BLOCK then
      return here()
    end
    address_of(found.block, function(address)
      if not address then
        return cb("the nvim in " .. found.cwd .. " cannot be reached")
      end
      local lua = behind and [[require("better-review").command(_A, false, true)]] or "vim.cmd.stopinsert() vim.cmd.Review(_A)"
      local expr = ("luaeval('vim.schedule(function() %s end)', '%s')"):format(lua, (link:gsub("'", "''")))
      run({ "nvim", "--server", address, "--remote-expr", expr }, { timeout = 3000 }, function(failed)
        if failed then
          return cb(("the nvim in %s does not answer: %s"):format(found.cwd, failed))
        end
        if behind then
          return cb()
        end
        M.show(found.session, found.window, cb)
      end)
    end)
  end)
end

local queue = {}

local function next_behind()
  local repo, iid, link, here, cb = unpack(queue[1] or {})
  if not repo then
    return
  end
  local function done()
    table.remove(queue, 1)
    next_behind()
  end
  M.open(repo, iid, link, function()
    here()
    done()
  end, function(err)
    cb(err)
    done()
  end, true)
end

---Like M.open, but the user stays where they are. One after the other, so that several of one project share a new tab.
function M.open_behind(...)
  table.insert(queue, { ... })
  if #queue == 1 then
    next_behind()
  end
end

return M
