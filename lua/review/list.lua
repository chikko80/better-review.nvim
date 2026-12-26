-- The list of open merge requests, on GitHub pull requests.
local forge_of = require("review.forge")
local keymap = require("review.keys")
local status = require("review.status")
local M = {}

local function text_of(parts)
  return table.concat(vim.tbl_map(function(part)
    return part[1]
  end, parts))
end

local function width_of(parts)
  return vim.fn.strdisplaywidth(text_of(parts)) + 2 * (#parts - 1)
end

---Sets the `columns` of all. Each has parts: text and highlight group
---@param last fun(mr: table): string? the newest commit the user has reviewed
---@param sign string "!" or "#"
---@return integer[] wide
local function set_columns(mrs, last, sign)
  local wide = { 0, 0, 0 }
  for _, mr in ipairs(mrs) do
    local head = last(mr)
    mr.columns = {
      { { sign .. mr.iid } },
      { not head and { "○ to review", "ReviewMuted" } or head == mr.head and { "✓ reviewed", "ReviewGreen" } or { "● new commits", "ReviewYellow" } },
      require("review.merge").lines(mr.merge, mr.open),
    }
    for i, parts in ipairs(mr.columns) do
      wide[i] = math.max(wide[i], width_of(parts))
    end
  end
  return wide
end

local function title(forge)
  local hidden = vim.g.review_hide_drafts == true
  return ("Open %ss%s · %s %s drafts · %s draft/ready · %s merge"):format(
    forge.what, hidden and ", no drafts" or "", keymap.show("list_hide_drafts"), hidden and "show" or "hide", keymap.show("list_draft"), keymap.show("list_merge"))
end

---Asks for the list again
---@param mrs table[] is changed in place, the ones that are not open any more are gone
---@param done fun(err: string?)
local function update(repo, mrs, done)
  forge_of(repo).open_mrs(repo, function(err, new)
    if err then
      return done(err)
    end
    local by_iid, count = {}, 0
    for _, mr in ipairs(new) do
      by_iid[mr.iid] = mr
    end
    for i = 1, #mrs do -- the order stays, the cursor is on one of them
      local mr = by_iid[mrs[i].iid]
      mrs[i] = nil
      if mr then
        count = count + 1
        mrs[count] = mr
      end
    end
    done()
  end)
end

---For update, if nothing depends on it
---@param done fun()
local function refreshed(done)
  return function(err)
    if err then
      return vim.notify("The list is not up to date: " .. err, vim.log.levels.WARN)
    end
    done()
  end
end

---Switches one between draft and ready, after asking
---@param done fun() it is changed
local function toggle_draft(repo, mr, done)
  local draft, forge = not mr.merge.draft, forge_of(repo)
  local name = forge.sign .. mr.iid
  local question = (draft and "Make this a draft on %s?" or "Mark this as ready on %s, for everyone?"):format(forge.name)
  if vim.fn.confirm(("%s\n%s %s"):format(question, name, mr.title), "&Yes\n&No", 1) ~= 1 then
    return
  end
  local finish = status.start((draft and "Making %s a draft…" or "Marking %s as ready…"):format(name), false, forge.name)
  forge.set_draft(repo, mr.iid, draft, function(err)
    if err then
      return finish(("%s did not change %s: %s"):format(forge.name, name, err), vim.log.levels.ERROR)
    end
    finish(("%s is %s"):format(name, draft and "a draft" or "ready"))
    done()
  end)
end

---Merges one that is ready, after asking
---@param mrs table[] see update
---@param reviewed boolean the user has reviewed all of it
---@param done fun() the list has changed
local function merge(repo, mr, mrs, reviewed, done)
  local iid, head, forge = mr.iid, mr.head, forge_of(repo)
  local name = forge.sign .. iid
  local function is_ready(now, say)
    local ready, lines = require("review.merge").is_ready(now.merge, now.open)
    if not ready then
      say(("Not merged, %s is not ready: %s"):format(name, text_of(lines)), vim.log.levels.WARN)
    end
    return ready
  end
  if not is_ready(mr, vim.notify) then
    return
  end
  local question = ("Merge this into %s%s? This cannot be undone.%s\n%s %s"):format(
    mr.target, mr.method and (" (%s)"):format(mr.method) or "", reviewed and "" or " You have not reviewed all of it.", name, mr.title)
  if vim.fn.confirm(question, "&Yes\n&No", 2) ~= 1 then -- a hasty Enter does nothing
    return
  end
  local finish = status.start(("Merging %s…"):format(name), true, forge.name)
  update(repo, mrs, function(update_err) -- the list may be old
    if update_err then
      return finish(("Not merged, %s could not be checked: %s"):format(name, update_err), vim.log.levels.ERROR)
    end
    done()
    local now = vim.iter(mrs):find(function(other)
      return other.iid == iid
    end)
    if not now then
      return finish(("Not merged, %s is not open any more"):format(name), vim.log.levels.WARN)
    elseif now.head ~= head or now.target ~= mr.target then
      return finish(("Not merged, %s has just changed: look at it again"):format(name), vim.log.levels.WARN)
    elseif not is_ready(now, finish) then
      return
    end
    forge.merge(repo, iid, head, function(err)
      if err then
        return finish(("%s did not merge %s: %s"):format(forge.name, name, err), vim.log.levels.ERROR)
      end
      finish(("Merged %s into %s"):format(name, mr.target), nil, true)
      update(repo, mrs, refreshed(done))
    end, now.method)
  end)
end

---@param on { last: fun(mr: table): string?, hide_drafts: fun(on: boolean), open: fun(mr: table) }
function M.show(repo, mrs, on)
  require("review.colors").setup()
  local forge = forge_of(repo)
  local wide = set_columns(mrs, on.last, forge.sign)
  local function refresh(picker)
    if not picker.closed then
      picker.title = title(forge)
      picker:update_titles()
      picker:refresh()
    end
  end
  local function changed(picker)
    wide = set_columns(mrs, on.last, forge.sign)
    refresh(picker)
  end
  ---GitHub only starts to look whether something can be merged when it is asked, and that takes some seconds
  local function watch(picker, tries)
    local checking = vim.iter(mrs):any(function(mr)
      return mr.merge.by and require("review.merge").is_checking(mr.merge)
    end)
    if checking and tries > 0 then
      vim.defer_fn(function()
        if not picker.closed then
          update(repo, mrs, function(err)
            if not err then
              changed(picker)
              watch(picker, tries - 1)
            end
          end)
        end
      end, 2000)
    end
  end
  local keys = {}
  for action, does in pairs({ list_hide_drafts = "review_hide_drafts", list_draft = "review_toggle_draft", list_merge = "review_merge" }) do
    for _, lhs in ipairs(keymap.of(action)) do
      keys[lhs:gsub("^<.*>$", string.lower)] = { does, mode = { "n", "i" } }
    end
  end
  local has_keys = package.loaded.snacks ~= nil
  vim.ui.select(mrs, {
    prompt = has_keys and title(forge) or ("Open %ss"):format(forge.what),
    snacks = {
      matcher = { fuzzy = false }, -- typing "ready" is a filter: not also what has these letters somewhere
      layout = { layout = { width = 0.8, max_width = 160 } },
      transform = function(item)
        return not (vim.g.review_hide_drafts == true and item.item.merge.draft)
      end,
      on_show = function(picker) watch(picker, 5) end,
      win = { input = { keys = keys }, list = { keys = keys } },
      actions = {
        review_hide_drafts = function(picker)
          on.hide_drafts(vim.g.review_hide_drafts ~= true)
          refresh(picker)
        end,
        review_toggle_draft = function(picker, item)
          if item then
            toggle_draft(repo, item.item, function()
              update(repo, mrs, refreshed(function()
                changed(picker)
              end))
            end)
          end
        end,
        review_merge = function(picker, item)
          if item then
            merge(repo, item.item, mrs, on.last(item.item) == item.item.head, function()
              changed(picker)
            end)
          end
        end,
      },
    },
    format_item = function(mr, with_colors) -- snacks.nvim takes parts too
      local out = {}
      for i, parts in ipairs(mr.columns) do
        for _, part in ipairs(parts) do
          vim.list_extend(out, { part, { "  " } })
        end
        table.insert(out, { (" "):rep(wide[i] - width_of(parts)) })
      end
      table.insert(out, { ("%s  (%s)"):format((mr.title:gsub("^Draft: ", "")), mr.author) }) -- the column says draft
      return with_colors and out or text_of(out)
    end,
  }, function(mr)
    if mr then
      on.open(mr)
    end
  end)
end

return M
