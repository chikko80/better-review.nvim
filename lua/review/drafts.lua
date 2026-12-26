-- Comments that were written here and not sent yet.
--
-- A draft: { id, body, at, path, side, line, from, first, text, base, start, head, old_path, ends }, or for a reply { id, body, at, reply_to }.
-- `text` is what the line says, to find it again after new commits. `base`, `start` and `head` are the version it
-- was written on, and `ends` its first and last line in both halves of that version (see diff.position).
-- `part`: it was written while only some commits were shown (see commits.note_place).
local diff = require("review.diff")
local find_line = require("review.lsp").find_line
local store = require("review.store")
local lines_of = require("review.threads").lines
local M = {}
local KIND = "comments"

---@return table[]
function M.all(id)
  return store.read(id, KIND)
end

---Adds a draft, or changes the one with the same id. Without a body it is deleted.
function M.save(id, draft)
  local drafts = M.all(id) -- again: another nvim may have changed them
  local index = #drafts + 1
  for i, other in ipairs(drafts) do
    if other.id == draft.id then
      index = i
    end
  end
  if vim.trim(draft.body or "") == "" then
    if drafts[index] then
      table.remove(drafts, index)
    end
  else
    drafts[index] = draft
  end
  store.write(id, KIND, drafts)
end

function M.delete(id, draft)
  M.save(id, { id = draft.id })
end

---@param place { file: table, side: string, line: integer, from: integer, first: table? } first: see threads.lua
---@param mr review.Mr
function M.new(place, mr)
  local file, start = place.file, place.first or { side = place.side, line = place.from }
  return {
    path = file.path, old_path = file.old_path, side = place.side, line = place.line, from = place.from, first = place.first,
    text = file[place.side .. "_lines"][place.line], base = mr.base, start = mr.start, head = mr.head,
    ends = { diff.position(file, start.side, start.line), diff.position(file, place.side, place.line) },
  }
end

---Where a draft is in the files shown now: its line, or nil if that is gone
local function find(draft, files)
  for _, file in ipairs(files) do
    if file.path == draft.path then
      if draft.part then
        return draft.part.line and find_line(file[draft.side .. "_lines"], draft.part.line, draft.text), file
      end
      return find_line(file[draft.side .. "_lines"], draft.line, draft.text), file
    end
  end
end

---The threads to show: those of GitLab, with the drafts in them
---@param changes table[]? what GitLab's threads do not have yet: { draft, author } is new, { edit, body } changed, { edit } deleted,
---{ resolve, resolved } resolved or opened again
function M.merge(threads, drafts, files, changes)
  local changed, resolved, new = {}, {}, {}
  for _, change in ipairs(changes or {}) do
    if change.draft then
      new[#new + 1] = { draft = change.draft, author = change.author, at = change.draft.at, body = change.draft.body, sending = true }
    elseif change.resolve then
      resolved[change.resolve] = change.resolved
    else
      changed[change.edit] = change
    end
  end
  local out, by_id = {}, {}
  for _, thread in ipairs(threads) do
    local notes = {}
    for _, note in ipairs(thread.notes) do
      local change = changed[note.edit]
      if not change then
        notes[#notes + 1] = note
      elseif change.body then
        notes[#notes + 1] = vim.tbl_extend("force", note, { body = change.body })
      end
    end
    if #notes > 0 then
      local copy = vim.tbl_extend("force", thread, { notes = notes })
      if resolved[thread.id] ~= nil then
        copy.resolved = resolved[thread.id]
      end
      out[#out + 1], by_id[thread.id] = copy, copy
    end
  end
  for _, draft in ipairs(drafts) do
    new[#new + 1] = { author = "You, not sent", at = draft.at, body = draft.body, draft = draft, private = true }
  end
  for _, note in ipairs(new) do
    local draft = note.draft
    if note.sending then
      note.draft = nil
    end
    local thread = by_id[draft.reply_to]
    if thread then
      table.insert(thread.notes, note)
      thread.resolved = false -- or the reply is hidden
    else
      local line = draft.path and find(draft, files)
      out[#out + 1] = {
        id = draft.id, path = draft.path, side = draft.side, outdated = draft.path and not line or nil, notes = { note },
        origin = { base = draft.base, head = draft.head, line = draft.line, from = draft.from, first = draft.first },
        first = not draft.part and draft.first or nil, -- its number is one of that version
        line = line or draft.line, from = draft.from and draft.from + (line or draft.line) - draft.line,
      }
    end
  end
  return out
end

---What GitLab wants to know about the place of a draft: in the version shown now, or else in the one it was written on
---@param mr review.Mr
function M.position(draft, files, mr)
  local line, file = find(draft, files)
  local ends = draft.ends
  -- One written on some of the commits is sent as that, GitLab finds its place; unless it is sure where it is in all
  if line and (not draft.part or draft.part.exact == mr.head) then
    local from = math.max(1, draft.from + line - draft.line)
    local start = draft.first
    local start_line = start and find_line(file[start.side .. "_lines"], start.line, start.text)
    ends = {
      start_line and diff.position(file, start.side, start_line) or diff.position(file, draft.side, from),
      diff.position(file, draft.side, line),
    }
  else
    mr, file = draft, { path = draft.path, old_path = draft.old_path }
  end
  local first, last = ends[1], ends[2]
  local position = {
    position_type = "text", base_sha = mr.base, start_sha = mr.start or mr.base, head_sha = mr.head,
    old_path = file.old_path or file.path, new_path = file.path,
    old_line = last.type ~= "new" and last.old or nil, new_line = last.type ~= "old" and last.new or nil,
  }
  -- An unchanged line is in both halves. GitLab keeps the type, which tells us later that it was the left one.
  local left = draft.side == "old" and not last.type and "old" or nil
  if draft.from ~= draft.line or draft.first or left then
    local hash = require("review.sha1")(file.path)
    local function range_end(at)
      return {
        line_code = ("%s_%d_%d"):format(hash, at.old, at.new), type = at.type or left,
        old_line = at.type ~= "new" and at.old or nil, new_line = at.type ~= "old" and at.new or nil,
      }
    end
    position.line_range = { start = range_end(first), ["end"] = range_end(last) }
  end
  return position
end

---All drafts as text for an AI agent
---@param title string
function M.text(threads, title)
  local out, count = {}, 0
  for _, thread in ipairs(threads) do
    local mine = vim.tbl_filter(function(note)
      return note.draft ~= nil
    end, thread.notes)
    if #mine > 0 then
      count = count + 1
      local where = "about the whole merge request"
      if thread.path then
        where = ("%s:%s"):format(thread.path, thread.line and lines_of(thread) or "")
          .. (thread.side == "old" and not thread.first and " (a removed line, number in the old file)" or "")
          .. (thread.outdated and " (in an older version)" or "")
      end
      table.insert(out, ("## %d. %s"):format(count, where))
      if mine[1].draft.text then
        table.insert(out, "Code: `" .. vim.trim(mine[1].draft.text) .. "`")
      end
      for _, note in ipairs(thread.notes) do
        table.insert(out, note.draft and note.body or ("> %s: %s"):format(note.author, (note.body:gsub("\n", "\n> "))))
      end
    end
  end
  table.insert(out, 1, "I reviewed " .. title .. ". Please address every comment below. Lines with > are what others wrote.")
  return table.concat(out, "\n\n") .. "\n"
end

return M
