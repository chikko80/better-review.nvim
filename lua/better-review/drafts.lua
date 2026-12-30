-- Comments that were written here and not sent yet.
--
-- A draft: { id, body, at, path, side, line, from, first, text, base, start, head, old_path, ends }, or for a reply { id, body, at, reply_to }.
-- One about a whole file has no `side` and nothing about lines, one about the whole merge request no `path` either.
-- `text` is what the line says, to find it again after new commits. `base`, `start` and `head` are the version it
-- was written on, and `ends` its first and last line in both halves of that version (see diff.position).
-- An answer to another draft has its id in `reply_to`. `agent`: an agent wrote it, as an answer or on its own (comment.lua). `resolved`: only of the first one of a thread.
-- `part`: it was written while only some commits were shown (see commits.note_place).
local diff = require("better-review.diff")
local find_line = require("better-review.lsp").find_line
local store = require("better-review.store")
local M = {}
local KIND = "comments"

---@return table[]
function M.all(id)
  return store.read(id, KIND)
end

---Where they are, for an agent that answers one
function M.file(id)
  return store.path(id, KIND)
end

---Adds a draft, or changes the one with the same id. Without a body it is deleted, with the answers below it.
function M.save(id, draft)
  store.update(M.file(id), function(drafts)
    local index = #drafts + 1
    for i, other in ipairs(drafts) do
      if other.id == draft.id then
        index = i
      end
    end
    if vim.trim(draft.body or "") ~= "" then
      drafts[index] = draft
      return
    end
    for i = #drafts, 1, -1 do
      if drafts[i].id == draft.id or drafts[i].reply_to == draft.id then
        table.remove(drafts, i)
      end
    end
  end)
end

function M.delete(id, draft)
  M.save(id, { id = draft.id })
end

---Marks one as resolved, or opens it again
function M.resolve(id, draft_id, resolved)
  store.update(M.file(id), function(drafts)
    for _, draft in ipairs(drafts) do
      if draft.id == draft_id then
        draft.resolved = resolved or nil
      end
    end
  end)
end

function M.new_id()
  return ("draft-%d-%d"):format(os.time(), vim.uv.hrtime())
end

---An agent answers one
---@param file string see M.file
---@return boolean whether it is still there
function M.answer(file, draft_id, body)
  local found = false
  store.update(file, function(drafts)
    for _, draft in ipairs(drafts) do
      found = found or draft.id == draft_id and not (draft.agent and draft.reply_to)
    end
    if not found then
      return false
    end
    table.insert(drafts, { id = M.new_id(), reply_to = draft_id, agent = true, body = body, at = os.date("!%Y-%m-%dT%H:%M:%SZ") })
  end)
  return found
end

---@param draft_id string?
---@return table? draft if there is one with that id
function M.find(id, draft_id)
  return vim.iter(M.all(id)):find(function(draft)
    return draft.id == draft_id
  end)
end

---The open ones of the user, as they go to GitLab: with what they added below them, without what agents wrote
---@param for_agent boolean? also comments of an agent that the user has answered: nobody on GitLab could see what that is about
---@return table[]
function M.open(id, for_agent)
  local out, by_id = {}, {}
  for _, draft in ipairs(M.all(id)) do
    local parent = by_id[draft.reply_to]
    by_id[draft.id] = parent or draft
    if parent and not draft.agent then
      parent.body = parent.body .. "\n\n" .. draft.body
      if for_agent and parent.agent and not parent.resolved and not vim.list_contains(out, parent) then
        out[#out + 1] = parent
      end
    elseif not parent and not draft.resolved and not draft.agent then
      out[#out + 1] = draft
    end
  end
  return out
end

---@param place { file: table, side: string?, line: integer?, from: integer?, first: table? } first: see threads.lua; only the file: about all of it
---@param mr review.Mr
function M.new(place, mr)
  if not place.line then
    return { path = place.file.path, old_path = place.file.old_path, base = mr.base, start = mr.start, head = mr.head }
  end
  local file, start = place.file, place.first or { side = place.side, line = place.from }
  return {
    path = file.path, old_path = file.old_path, side = place.side, line = place.line, from = place.from, first = place.first,
    text = file[place.side .. "_lines"][place.line], base = mr.base, start = mr.start, head = mr.head,
    ends = { diff.position(file, start.side, start.line), diff.position(file, place.side, place.line) },
  }
end

---Where a draft is in the files shown now: its line, or nil if that is gone or it is about the whole file; and the file
local function find(draft, files)
  for _, file in ipairs(files) do
    if file.path == draft.path then
      if not draft.side then
        return nil, file
      elseif draft.part then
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
    new[#new + 1] = draft.agent and { author = "Claude", at = draft.at, body = draft.body, agent = draft, private = true }
      or { author = "You, not sent", at = draft.at, body = draft.body, draft = draft, private = true }
  end
  for _, note in ipairs(new) do
    local draft = note.draft or note.agent
    if note.sending then
      note.draft = nil
    end
    local thread = by_id[draft.reply_to]
    if thread then
      table.insert(thread.notes, note)
      thread.resolved = thread.here and thread.resolved -- one of GitLab opens, or the reply is hidden
    else
      local line, file = find(draft, files)
      out[#out + 1] = {
        id = draft.id, here = not note.sending, resolved = draft.resolved == true, resolvable = not note.sending, path = draft.path, side = draft.side, outdated = draft.path and not (line or file and not draft.side) or nil, notes = { note },
        origin = { base = draft.base, head = draft.head, line = draft.line, from = draft.from, first = draft.first },
        first = not draft.part and draft.first or nil, -- its number is one of that version
        line = line or draft.line, from = draft.from and draft.from + (line or draft.line) - draft.line,
      }
    end
    by_id[draft.id or ""] = thread or out[#out] -- for the answers to it
  end
  return out
end

---What GitLab wants to know about the place of a draft: in the version shown now, or else in the one it was written on
---@param mr review.Mr
function M.position(draft, files, mr)
  local line, file = find(draft, files)
  if not draft.side then
    mr, file = file and mr or draft, file or draft
    return { position_type = "file", base_sha = mr.base, start_sha = mr.start or mr.base, head_sha = mr.head,
      old_path = file.old_path or file.path, new_path = file.path }
  end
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
    local hash = require("better-review.sha1")(file.path)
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

return M
