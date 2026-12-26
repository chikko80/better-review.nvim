-- The list of open merge requests.
local gitlab = require("review.gitlab")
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
---@return integer[] wide
local function set_columns(mrs, last)
  local wide = { 0, 0, 0 }
  for _, mr in ipairs(mrs) do
    local head = last(mr)
    mr.columns = {
      { { "!" .. mr.iid } },
      { not head and { "○ to review", "ReviewMuted" } or head == mr.head and { "✓ reviewed", "ReviewGreen" } or { "● new commits", "ReviewYellow" } },
      require("review.merge").lines(mr.merge, mr.open),
    }
    for i, parts in ipairs(mr.columns) do
      wide[i] = math.max(wide[i], width_of(parts))
    end
  end
  return wide
end

local function title()
  local hidden = vim.g.review_hide_drafts == true
  return ("Open merge requests%s · Ctrl-d %s drafts · Ctrl-Shift-d draft/ready"):format(hidden and ", no drafts" or "", hidden and "show" or "hide")
end

---Switches one between draft and ready on GitLab, after asking
---@param done fun() all of `mrs` are what GitLab has now
local function toggle_draft(repo, mr, mrs, done)
  local draft = not mr.merge.draft
  local question = draft and "Make this a draft on GitLab?" or "Mark this as ready on GitLab, for everyone?"
  if vim.fn.confirm(("%s\n!%d %s"):format(question, mr.iid, mr.title), "&Yes\n&No", 1) ~= 1 then
    return
  end
  gitlab.set_draft(repo, mr.iid, draft, function(err)
    if err then
      return vim.notify(("GitLab did not change !%d: %s"):format(mr.iid, err), vim.log.levels.ERROR)
    end
    gitlab.open_mrs(repo, function(list_err, new)
      if list_err then
        return vim.notify("Changed, but the list is not up to date: " .. list_err, vim.log.levels.WARN)
      end
      local by_iid = {}
      for _, other in ipairs(new) do
        by_iid[other.iid] = other
      end
      for i, old in ipairs(mrs) do -- the same places, the cursor is on one of them
        mrs[i] = by_iid[old.iid] or old
      end
      done()
    end)
  end)
end

---@param on { last: fun(mr: table): string?, hide_drafts: fun(on: boolean), open: fun(mr: table) }
function M.show(repo, mrs, on)
  require("review.colors").setup()
  local wide = set_columns(mrs, on.last)
  local function refresh(picker)
    if not picker.closed then
      picker.title = title()
      picker:update_titles()
      picker:refresh()
    end
  end
  local keys = { ["<c-d>"] = { "review_hide_drafts", mode = { "n", "i" } }, ["<c-s-d>"] = { "review_toggle_draft", mode = { "n", "i" } } }
  local has_keys = package.loaded.snacks ~= nil
  vim.ui.select(mrs, {
    prompt = has_keys and title() or "Open merge requests",
    snacks = {
      matcher = { fuzzy = false }, -- typing "ready" is a filter: not also what has these letters somewhere
      layout = { layout = { width = 0.8, max_width = 160 } },
      transform = function(item)
        return not (vim.g.review_hide_drafts == true and item.item.merge.draft)
      end,
      win = { input = { keys = keys }, list = { keys = keys } },
      actions = {
        review_hide_drafts = function(picker)
          on.hide_drafts(vim.g.review_hide_drafts ~= true)
          refresh(picker)
        end,
        review_toggle_draft = function(picker, item)
          if item then
            toggle_draft(repo, item.item, mrs, function()
              wide = set_columns(mrs, on.last)
              refresh(picker)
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
