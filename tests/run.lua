-- nvim --clean --headless -l tests/run.lua
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))))
vim.opt.rtp:prepend(root)
vim.cmd("runtime plugin/better-review.lua")
vim.o.columns, vim.o.lines, vim.o.swapfile = 160, 40, false
vim.g.review_ignore_space = false -- same
vim.g.review_hide_commits = true -- until the tests of the box: most reviews here have one commit
-- Most tests press keys of a config, the last one the defaults
local own_keys = {
  next_file = "}", prev_file = "{", next_unreviewed = "]r", prev_unreviewed = "[r", first_unreviewed = "[R", next_change = { ")", "]c" }, prev_change = { "(", "[c" },
  next_comment = "]n", prev_comment = "[n", delete_comment = "d", fold = "zf", help = "?", toggle_one_column = "zs", toggle_one_file = "zo",
  toggle_reviewed_files = "zr", toggle_spaces = "zw", toggle_grey = "zg", toggle_commits = "zc",
}
vim.g.review_keys = own_keys
require("better-review.agents").can_tell = function() return true end -- also where there is no Rex

local user_data = vim.fn.stdpath("data") -- before HOME is another one
local temp = vim.fn.tempname()
vim.fn.mkdir(temp .. "/bin", "p")
vim.env.XDG_CACHE_HOME, vim.env.XDG_STATE_HOME = temp .. "/cache", temp .. "/state"
vim.env.PATH = temp .. "/bin:" .. vim.env.PATH
vim.env.HOME = temp .. "/home" -- not the logs of the user's Claude sessions
vim.env.GIT_CONFIG_GLOBAL, vim.env.GIT_CONFIG_SYSTEM = "/dev/null", "/dev/null"

local diff, git, rows = require("better-review.diff"), require("better-review.git"), require("better-review.rows")
local function eq(got, want)
  if not vim.deep_equal(got, want) then
    error(("got %s, want %s"):format(vim.inspect(got), vim.inspect(want)), 2)
  end
end

local messages = {}
vim.notify = function(message)
  table.insert(messages, message)
end
local function said(text)
  return vim.iter(messages):any(function(m)
    return m:find(text, 1, true) ~= nil
  end)
end
local function wait(what, fn)
  assert(vim.wait(5000, fn, 5), "timed out: " .. what .. "\nmessages: " .. vim.inspect(messages))
end

local function write(path, text, executable)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local handle = assert(io.open(path, "wb"))
  handle:write(text)
  handle:close()
  if executable then
    vim.uv.fs_chmod(path, tonumber("755", 8))
  end
end

local function sh(dir, ...)
  local result = vim.system({ ... }, { cwd = dir }):wait()
  assert(result.code == 0, table.concat({ ... }, " ") .. ": " .. result.stderr)
  return vim.trim(result.stdout)
end

local function commit(repo, message)
  sh(repo, "git", "add", "-A")
  sh(repo, "git", "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", message)
  return sh(repo, "git", "rev-parse", "HEAD")
end

local function numbered(count, change)
  local lines = {}
  for i = 1, count do
    lines[i] = change and change[i] or "line " .. i
  end
  return table.concat(vim.iter(lines):flatten():totable(), "\n") .. "\n"
end

-- A project with every kind of change ------------------------------------------------

local repo = temp .. "/shop"
vim.fn.mkdir(repo)
sh(repo, "git", "init", "-qb", "main")
write(repo .. "/src/cart.lua", numbered(100))
write(repo .. "/src/gone.lua", "a\nb\n")
write(repo .. "/src/helper.lua", "x\ny\n") -- stays as it is
write(repo .. "/src/old name.lua", numbered(20))
write(repo .. "/logo.png", "\0\1\2")
write(repo .. "/no_newline.txt", "one\ntwo")
write(repo .. "/link", "was a file\n")
write(repo .. "/zz_after.txt", "diff --git a/x b/x\n--- old\n")
local base = commit(repo, "base")
sh(repo, "git", "checkout", "-qb", "feature")
write(repo .. "/src/cart.lua", numbered(100, {
  [10] = "line ten",
  [50] = { "line 50 changed", "added after 50", "added too" },
  [90] = {},
}))
os.remove(repo .. "/src/gone.lua")
os.rename(repo .. "/src/old name.lua", repo .. "/src/neü.lua")
write(repo .. "/src/neü.lua", numbered(20, { [5] = "line five" }))
write(repo .. "/logo.png", "\0\1\3")
write(repo .. "/no_newline.txt", "one\ntwo!")
os.remove(repo .. "/link")
vim.uv.fs_symlink("target", repo .. "/link")
write(repo .. "/zz_after.txt", "diff --git a/x b/x\n+++ new\n")
write(repo .. "/src/added.lua", "x\ny\n")
write(repo .. "/empty.txt", "")
local head = commit(repo, "change")
sh(repo, "git", "checkout", "-q", "main")
sh(repo, "git", "remote", "add", "origin", "git@gitlab.example.com:acme/web/shop.git")

local files, by_path
do
  local done
  git.diff(repo, base, head, function(err, result)
    assert(not err, err)
    files, by_path, done = result, {}, true
    for _, file in ipairs(result) do
      by_path[file.path] = file
    end
  end)
  wait("diff", function()
    return done
  end)
end

local tests = {}
local function test(name, fn)
  table.insert(tests, { name, fn })
end

test("reads every kind of change", function()
  local function brief(path)
    local f = assert(by_path[path], path)
    return { f.status, f.added, f.removed, #f.hunks }
  end
  eq(#files, 9)
  eq(brief("src/cart.lua"), { "M", 4, 3, 3 })
  eq(brief("src/gone.lua"), { "D", 0, 2, 1 })
  eq(brief("src/added.lua"), { "A", 2, 0, 1 })
  eq(brief("empty.txt"), { "A", 0, 0, 0 })
  eq(brief("src/neü.lua"), { "R", 1, 1, 1 })
  eq(by_path["src/neü.lua"].old_path, "src/old name.lua")
  eq(by_path["logo.png"].binary, true)
  eq(brief("no_newline.txt"), { "M", 1, 1, 1 })
  eq(brief("link"), { "T", 1, 1, 2 })
  eq(brief("zz_after.txt"), { "M", 1, 1, 1 }) -- after a type change, and with text that looks like a diff
  eq(by_path["src/cart.lua"].changes[2], { old = 50, old_n = 1, new = 50, new_n = 3 })
end)

test("whole files: both halves hold every line once, in order, aligned", function()
  local all = {}
  for path in pairs(by_path) do
    all[path] = true
  end
  local seen = {}
  for _, row in ipairs(rows.build(files, all)) do
    if row.kind == "line" then
      local s = seen[row.file.path] or { old = {}, new = {} }
      seen[row.file.path] = s
      for _, side in ipairs({ "old", "new" }) do
        if row[side] then
          table.insert(s[side], rows.text(row, side))
        end
      end
      if not row.change then
        eq(rows.text(row, "old"), rows.text(row, "new"))
      end
    end
  end
  for path, s in pairs(seen) do
    eq(s.old, by_path[path].old_lines)
    eq(s.new, by_path[path].new_lines)
  end
end)

test("hidden lines, and unfolding a part", function()
  local cart = by_path["src/cart.lua"]
  local function gaps(unfolded)
    local out = {}
    for _, row in ipairs(rows.build({ cart }, { ["src/cart.lua"] = unfolded })) do
      if row.kind == "gap" then
        table.insert(out, { row.from, row.to })
      end
    end
    return out
  end
  eq(gaps(nil), { { 1, 6 }, { 14, 46 }, { 56, 88 }, { 95, 101 } })
  eq(gaps({ [20] = true, [21] = true }), { { 1, 6 }, { 14, 19 }, { 22, 46 }, { 56, 88 }, { 95, 101 } })
  eq(gaps(true), {})
  -- Only what was hidden is marked (and drawn grey), not the lines around a change
  local grey = {}
  for _, row in ipairs(rows.build({ cart }, { ["src/cart.lua"] = { [20] = true, [21] = true } })) do
    if row.unfolded then
      table.insert(grey, row.new)
    end
  end
  eq(grey, { 20, 21 })
end)

test("pairs the similar lines of a block", function()
  local file = { old_lines = { "call(alpha)" }, new_lines = { "-- why", "call(alpha, beta)" } }
  eq(diff.pair(file, { old = 1, old_n = 1, new = 1, new_n = 2 }), { { nil, 1 }, { 1, 2 } })
end)

test("changed words", function()
  local old, new = diff.words("let total = price;", "let total = price + tax;")
  eq({ old, new }, { {}, { { 17, 23 } } })
  eq({ diff.words("aaa bbb ccc", "xxx yyy zzz") }, { {}, {} }) -- nothing in common: no marks
  eq({ diff.words("", "let a = 1;") }, { {}, {} }) -- an empty line has no words
  eq({ diff.words("let a = 1;", "") }, { {}, {} })
end)

test("nearest identical line", function()
  local find = require("better-review.lsp").find_line
  eq(find({ "a", "x", "b", "x" }, 4, "x"), 4)
  eq(find({ "x", "b", "c", "d", "x" }, 2, "x"), 1)
  eq(find({ "a" }, 9, "a"), 1)
  eq(find({ "a" }, 1, "zzz"), nil)
end)

-- The real thing, with stand-ins for glab, wt and the language server --------------------

local function mr_json(head_sha)
  return vim.json.encode({ title = "Better cart", diff_refs = { base_sha = base, start_sha = base, head_sha = head_sha } })
end
write(temp .. "/bin/glab", ("#!/bin/sh\necho \"$@\" >> %s/glab.log\ncase \"$*\" in \"api user\") echo '{\"id\":7}';; *POST*|*PUT*|*DELETE*) in=$(cat); printf '%%s\\n' \"$in\" >> %s/posts.log; case \"$in\" in *refused*) exit 1;; esac; echo '{}';; *mutation*) cat %s/draft.json;; *graphql*) cat %s/list.json;; *discussions*) cat %s/discussions.json;; *) cat %s/mr.json;; esac\n"):format(temp, temp, temp, temp, temp, temp), true)
write(temp .. "/discussions.json", "[]")
write(temp .. "/mr.json", mr_json(head))
local function fake_wt(script)
  write(temp .. "/bin/wt", "#!/bin/sh\necho \"$@\" >> " .. temp .. "/wt.log\n" .. script, true)
end
local worktree = temp .. "/reviews/feature"

local function keys(text)
  -- keycode() makes <S-CR> of <C-S-m>, a terminal sends two different keys
  vim.api.nvim_feedkeys(text == "<C-S-m>" and "\128\252\6M" or vim.keycode(text), "x", false)
end
local function line()
  return vim.api.nvim_get_current_line()
end
local function list_text()
  return table.concat(vim.api.nvim_buf_get_lines(vim.fn.bufnr("review://files/"), 0, -1, false), "\n")
end
---The file list, and the code map if it is open
local function list_and_map()
  local buf = vim.fn.bufwinid("review://map/") ~= -1 and vim.fn.bufnr("review://map/")
  return list_text() .. (buf and "\n" .. table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n") or "")
end
local function open(arg)
  messages = {}
  require("better-review.store").write("gitlab.example.com/acme/web/shop!" .. arg, "reviewed", vim.empty_dict()) -- else only what is new since then
  vim.cmd("Review " .. arg)
  wait("diff on screen", function()
    return vim.fn.search("line ten", "nw") > 0
  end)
end

test("says how to use it", function()
  vim.cmd.cd(repo)
  vim.cmd("Review nonsense")
  assert(said(":Review 90"))
end)

test("picks from the open merge requests", function()
  fake_wt("exit 1\n")
  local function answer(list)
    write(temp .. "/list.json", vim.json.encode({ data = { p1 = { mergeRequests = { nodes = list } } } }))
  end
  local store, id = require("better-review.store"), "gitlab.example.com/acme/web/shop!"
  store.write(id .. "7", "reviewed", { head = "abc" })
  store.write(id .. "12", "reviewed", { head = "old" })
  answer({
    { iid = "7", title = "Other", author = { name = "Ann" }, diffHeadSha = "abc", detailedMergeStatus = "MERGEABLE", headPipeline = { status = "SUCCESS" } },
    { iid = "5", title = "Draft: Better cart", author = { name = "Bo" }, diffHeadSha = "def", detailedMergeStatus = "DRAFT_STATUS", draft = true,
      resolvableDiscussionsCount = 3, resolvedDiscussionsCount = 1, headPipeline = vim.NIL },
    { iid = "12", title = "Third", author = { name = "Bo" }, diffHeadSha = "new", detailedMergeStatus = "MERGEABLE" },
  })
  local function rows()
    return vim.tbl_filter(function(l) return l:find("^    !") end, vim.api.nvim_buf_get_lines(0, 0, -1, false))
  end
  local function listed(want)
    wait("list: " .. vim.inspect(want), function() return vim.deep_equal(rows(), want) end)
  end
  vim.cmd("edit " .. temp .. "/file-before")
  vim.cmd("Review")
  listed({
    "    !7   ✓ reviewed     ✓ ready               Other  (Ann)",
    "    !5   ○ to review    ◌ draft  ◆ 2 threads  Better cart  (Bo)",
    "    !12  ● new commits  ✓ ready               Third  (Bo)",
  })
  assert(line():find("!7", 1, true), line())
  eq(#vim.tbl_filter(function(l) return l:find("graphql", 1, true) end, vim.fn.readfile(temp .. "/glab.log")), 1) -- asked once
  -- In the background: the overview stays, and it is loaded when the user goes there
  keys("j<S-CR>")
  eq(vim.api.nvim_buf_get_name(0), "review://overview")
  eq(#vim.api.nvim_tabpage_list_wins(0), 1)
  assert(said("Opened !5 in the background"), vim.inspect(messages))
  wait("loaded in the background", function()
    return vim.iter(vim.api.nvim_list_bufs()):any(function(buf)
      return vim.b[buf].winbuf_name ~= nil and vim.bo[buf].filetype == "review"
        and table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"):find("line ten", 1, true) ~= nil
    end)
  end)
  eq(vim.api.nvim_buf_get_name(0), "review://overview")
  assert(line():find("!5", 1, true), line())
  keys("<CR>")
  wait("picked one on screen", function()
    return vim.fn.search("line ten", "nw") > 0
  end)
  keys("q")
  wait("back in the list, on the same line", function() return line():find("!5", 1, true) end)
  keys("q")
  eq(vim.fs.basename(vim.api.nvim_buf_get_name(0)), "file-before")
  vim.cmd("bdelete review://overview")
  vim.cmd("Review")
  listed({
    "    !7   ✓ reviewed     ✓ ready               Other  (Ann)",
    "    !5   ○ to review    ◌ draft  ◆ 2 threads  Better cart  (Bo)",
    "    !12  ● new commits  ✓ ready               Third  (Bo)",
  })
  vim.fn.search("!5")
  keys("q")
  vim.cmd("Review")
  wait("the same line again", function() return line():find("!5", 1, true) end)

  keys("<C-d>")
  eq({ #rows(), store.read("settings").hide_drafts }, { 2, true })
  keys("<C-d>")
  eq(#rows(), 3)
  local confirm, yes = vim.fn.confirm, 1
  vim.fn.confirm = function() error("changing the draft asks nothing") end
  local function toggle(result)
    write(temp .. "/draft.json", vim.json.encode(result))
    vim.fn.search("!5")
    keys("<C-S-d>")
  end
  local function mutations()
    return #vim.tbl_filter(function(l) return l:find("mergeRequestSetDraft", 1, true) end, vim.fn.readfile(temp .. "/glab.log"))
  end
  eq(mutations(), 0)
  toggle({ data = { mergeRequestSetDraft = vim.NIL }, errors = { { message = "not allowed" } } })
  wait("refusal", function() return said("GitLab did not change !5: not allowed") end)
  answer({ { iid = "5", title = "Better cart", author = { name = "Bo" }, detailedMergeStatus = "MERGEABLE", draft = false } })
  toggle({ data = { mergeRequestSetDraft = { errors = {} } } })
  listed({ "    !5  ○ to review  ✓ ready  Better cart  (Bo)" }) -- the others are not open any more

  -- The menu
  local ui_select, offered, title = vim.ui.select, nil, nil
  local function menu(pick)
    vim.ui.select = function(items, opts, cb)
      offered, title = vim.tbl_map(opts.format_item, items), opts.prompt
      cb(items[pick])
    end
    vim.fn.search("!5")
    keys("S")
    vim.ui.select = ui_select
  end
  local before_menu = mutations()
  local mr_abc = { iid = "5", title = "Better cart", author = { name = "Bo" }, diffHeadSha = "abc", detailedMergeStatus = "MERGEABLE" }
  menu() -- closed without choosing
  eq({ title, offered }, { "!5 Better cart", { "Open the review", "Approve (not reviewed yet)", "Merge", "Make it a draft", "Tell an agent to rebase (no conflicts)", "Chapterize", "Close without merging" } })
  eq(mutations(), before_menu)
  answer({ { iid = "5", title = "Better cart", author = { name = "Bo" }, detailedMergeStatus = "DRAFT_STATUS", draft = true } })
  menu(4)
  listed({ "    !5  ○ to review  ◌ draft  Better cart  (Bo)" })
  eq(mutations(), before_menu + 1)
  menu()
  eq(offered, { "Open the review", "Approve (not reviewed yet)", "Mark as ready and merge", "Mark as ready", "Tell an agent to rebase (no conflicts)", "Chapterize", "Close without merging" })
  messages = {}
  menu(3)
  wait("looked", function() return said("GitLab did not say who can approve it") end)
  -- One with conflicts goes to an agent, any other does not
  local agents, told = require("better-review.agents"), nil
  local tell = agents.tell
  agents.tell = function(root, folder, text, _, _, what, task) told = { root, folder, what, task, text } end
  messages = {}
  menu(5)
  assert(said("Nothing to rebase, !5: no conflicts") and not told)
  answer({ { iid = "5", title = "Better cart", author = { name = "Bo" }, detailedMergeStatus = "CHECKING" } })
  vim.cmd("Review")
  listed({ "    !5  ○ to review  ◌ checking…  Better cart  (Bo)" })
  menu()
  eq(offered[5], "Tell an agent to rebase (still checking)")
  answer({ { iid = "5", title = "Better cart", author = { name = "Bo" }, sourceBranch = "feat/cart", targetBranch = "main", conflicts = true, detailedMergeStatus = "CONFLICT" } })
  vim.cmd("Review")
  listed({ "    !5  ○ to review  ✗ conflicts  Better cart  (Bo)" })
  menu(5)
  eq(offered[5], "Tell an agent to rebase")
  local text = table.remove(told)
  local root = vim.uv.fs_realpath(repo)
  eq(told, { root, root, "merge request", "the rebase of !5" })
  for _, part in ipairs({ "# Rebase !5: Better cart", "/merge_requests/5) has conflicts with `main`", "Rebase its branch `feat/cart` onto the newest `main`", "`" .. root .. "`", "--force-with-lease", "Never throw them away" }) do
    assert(text:find(part, 1, true), part .. "\n" .. text)
  end
  agents.tell = tell
  answer({ { iid = "5", title = "Better cart", author = { name = "Bo" }, detailedMergeStatus = "DRAFT_STATUS", draft = true } })
  vim.cmd("Review")
  listed({ "    !5  ○ to review  ◌ draft  Better cart  (Bo)" })
  local function approvals()
    return #vim.tbl_filter(function(l) return l:find("/approve", 1, true) end, vim.fn.readfile(temp .. "/glab.log"))
  end
  local before_approval = approvals()
  local no_confirm, question = vim.fn.confirm, nil
  vim.fn.confirm = function(text) question = text return 2 end
  menu(2)
  eq(offered[2], "Approve (not reviewed yet)")
  assert(question:find("Approve !5? You have not reviewed all of it.", 1, true), question)
  vim.wait(100)
  vim.fn.confirm = no_confirm
  answer({ mr_abc })
  store.write(id .. "5", "reviewed", { head = "old" })
  menu(4)
  listed({ "    !5  ● new commits  ✓ ready  Better cart  (Bo)" })
  menu()
  eq(offered[2], "Approve (new commits since your review)")
  eq(approvals(), before_approval)
  store.write(id .. "5", "reviewed", { head = "abc" })
  menu(2)
  eq(offered[2], "Approve")
  wait("approved", function() return said("Approved !5") end)
  eq(approvals(), before_approval + 1)
  wait("counts as reviewed", function() return store.read(id .. "5", "open").code == 0 end)
  store.write(id .. "5", "reviewed", vim.empty_dict())
  store.write(id .. "5", "open", vim.empty_dict())
  vim.fn.delete(temp .. "/posts.log")
  menu(1)
  wait("opened from the menu", function() return vim.fn.search("line ten", "nw") > 0 end)
  keys("q")
  wait("back in the list", function() return line():find("!5", 1, true) end)

  -- Merging
  local asked
  vim.fn.confirm = function(question) asked = question return yes end
  local function mr(extra)
    return vim.tbl_extend("force", { iid = "5", title = "Better cart", targetBranch = "main", diffHeadSha = "abc", detailedMergeStatus = "MERGEABLE" }, extra or {})
  end
  local function merges()
    return #vim.tbl_filter(function(l) return l:find("/merge -X PUT", 1, true) end, vim.fn.readfile(temp .. "/glab.log"))
  end
  ---@param before table in the list
  ---@param after table what GitLab says then
  local function merge(before, after, message)
    messages, asked = {}, nil
    answer({}) -- so that the next list is a new one
    vim.cmd("Review")
    listed({})
    answer({ before })
    vim.cmd("Review")
    wait("list", function() return #rows() == 1 end)
    answer({ after })
    vim.fn.search("!5")
    keys("<C-S-m>")
    wait(message, function() return said(message) end)
  end
  merge(mr({ detailedMergeStatus = "DRAFT_STATUS", draft = true, resolvableDiscussionsCount = 1 }), mr(), "not ready: ◌ draft  ◆ 1 thread")
  merge(mr({ resolvableDiscussionsCount = 1 }), mr(), "not ready: ◆ 1 thread")
  merge(mr({ detailedMergeStatus = vim.NIL }), mr(), "not ready")
  eq(asked, nil)
  merge(mr(), mr({ headPipeline = { status = "FAILED" } }), "not ready: ✗ pipeline failed")
  merge(mr(), mr({ diffHeadSha = "newer" }), "has just changed")
  assert(asked:find("into main", 1, true) and asked:find("not reviewed all", 1, true), asked)
  store.write(id .. "5", "reviewed", { head = "abc" })
  yes = 2
  answer({ mr() })
  vim.cmd("Review")
  listed({ "    !5  ✓ reviewed  ✓ ready  Better cart  (?)" })
  keys("<C-S-m>")
  assert(not asked:find("not reviewed", 1, true), asked)
  vim.wait(100)
  eq(merges(), 0)
  yes = 1
  merge(mr(), mr(), "Merged !5 into main")
  eq(merges(), 1)

  -- Only an approval is missing
  local function rights(left, can_approve, can_merge)
    local list = answer
    answer = function(nodes)
      write(temp .. "/list.json", vim.json.encode({ data = { p1 = { mergeRequests = { nodes = nodes } }, mergeRequestSetDraft = { errors = {} },
        project = { mergeRequest = { approvalsLeft = left, userPermissions = { canApprove = can_approve, canMerge = can_merge } } } } }))
    end
    return function() answer = list end
  end
  local waits, before = mr({ detailedMergeStatus = "NOT_APPROVED" }), approvals()
  for _, case in ipairs({ { 2, true, true, "2 approvals are missing" }, { 1, false, true, "you cannot give it" }, { 1, true, false, "not allowed to merge" } }) do
    local back = rights(case[1], case[2], case[3])
    merge(waits, waits, case[4])
    eq(asked, nil)
    back()
  end
  local back = rights(1, true, true)
  merge(waits, mr({ detailedMergeStatus = "NOT_APPROVED", headPipeline = { status = "FAILED" } }), "not ready: ✗ pipeline failed")
  assert(asked:find("Approve this yourself and merge it into main", 1, true), asked)
  merge(mr(), waits, "not ready: ● approval missing") -- the user was not asked to approve it
  yes = 2
  merge(waits, waits, "You can approve !5")
  vim.wait(100)
  eq({ approvals(), merges() }, { before, 1 })
  yes = 1
  menu()
  assert(vim.tbl_contains(offered, "Approve and merge"), vim.inspect(offered))
  merge(waits, waits, "Approving and merging !5…")
  wait("approved", function() return approvals() == before + 1 end)
  eq(merges(), 1) -- GitLab does not count it yet
  answer({ mr() })
  wait("merged", function() return said("Merged !5 into main") end)
  eq({ approvals(), merges() }, { before + 1, 2 })
  merge(waits, waits, "Approving and merging !5…")
  wait("approved", function() return approvals() == before + 2 end)
  answer({ mr({ detailedMergeStatus = "NEED_REBASE" }) }) -- GitLab only says that after the approval
  wait("not merged", function() return said("Approved !5. Not merged, !5 is not ready: ● needs a rebase") end)
  eq(merges(), 2)
  back()

  -- A draft: marked as ready first
  local draft, marked = mr({ detailedMergeStatus = "DRAFT_STATUS", draft = true }), mutations()
  back = rights(0, true, true)
  yes = 2
  merge(draft, draft, "!5 needs no approval")
  assert(asked:find("This is a draft. Mark it as ready and merge it into main", 1, true), asked)
  vim.wait(100)
  eq(mutations(), marked)
  yes = 1
  merge(draft, mr({ detailedMergeStatus = "DRAFT_STATUS", draft = true, diffHeadSha = "newer" }), "has just changed")
  eq(mutations(), marked)
  merge(draft, draft, "Marking !5 as ready and merging it…")
  wait("marked", function() return mutations() == marked + 1 end)
  eq(merges(), 2) -- GitLab still says draft
  answer({ mr() })
  wait("merged", function() return said("Merged !5 into main") end)
  eq({ mutations(), merges(), approvals() }, { marked + 1, 3, before + 2 })
  merge(draft, draft, "Marking !5 as ready and merging it…")
  wait("marked", function() return mutations() == marked + 2 end)
  answer({ waits }) -- nobody was asked to approve it
  wait("not merged", function() return said("Marked !5 as ready. Not merged, !5 is not ready: ● approval missing") end)
  eq({ merges(), approvals() }, { 3, before + 2 })
  back()
  back = rights(1, true, true) -- and an approval is missing
  merge(draft, draft, "Marking !5 as ready, approving and merging it…")
  assert(asked:find("This is a draft and an approval is missing", 1, true), asked)
  wait("marked", function() return mutations() == marked + 3 end)
  answer({ waits })
  wait("approved", function() return approvals() == before + 3 end)
  answer({ mr() })
  wait("merged", function() return said("Merged !5 into main") end)
  eq({ mutations(), merges(), approvals() }, { marked + 3, 4, before + 3 })
  back()
  local bodies = vim.fn.readfile(temp .. "/posts.log")
  eq(vim.json.decode(bodies[#bodies]), { sha = "abc" })

  -- The pipeline is running: GitLab merges it later
  local function sent()
    local all = vim.fn.readfile(temp .. "/posts.log")
    return vim.json.decode(all[#all])
  end
  local later = { sha = "abc", auto_merge = true, merge_when_pipeline_succeeds = true }
  local running = mr({ headPipeline = { status = "RUNNING" } }) -- the project does not ask for a pipeline
  back = rights(0, true, true)
  yes = 2
  merge(running, running, "!5 needs no approval")
  assert(asked:find("Let GitLab merge this into main when the pipeline passes?", 1, true), asked)
  vim.wait(100)
  eq(merges(), 4)
  menu()
  assert(vim.tbl_contains(offered, "Merge when the pipeline passes"), vim.inspect(offered))
  yes = 1
  merge(running, mr({ headPipeline = { status = "RUNNING" }, diffHeadSha = "newer" }), "has just changed")
  merge(running, mr({ headPipeline = { status = "FAILED" } }), "not ready: ✗ pipeline failed")
  eq(merges(), 4)
  merge(running, running, "GitLab merges !5 when the pipeline passes")
  eq({ merges(), sent() }, { 5, later })
  merge(running, mr({ headPipeline = { status = "SUCCESS" } }), "Merged !5 into main") -- it has just passed
  eq({ merges(), sent() }, { 6, { sha = "abc" } })
  merge(mr(), running, "not ready: ● pipeline running") -- the user was not asked to wait
  eq(merges(), 6)
  back()
  back = rights(1, true, true)
  local both = mr({ detailedMergeStatus = "NOT_APPROVED", headPipeline = { status = "RUNNING" } })
  merge(both, both, "Setting auto-merge for !5…")
  assert(asked:find("Approve this yourself, and let GitLab merge it into main when", 1, true), asked)
  wait("approved", function() return approvals() == before + 4 end)
  eq(merges(), 6)
  answer({ running })
  wait("set", function() return said("GitLab merges !5 when the pipeline passes") end)
  eq({ merges(), sent() }, { 7, later })
  back()
  local function cancels()
    return #vim.tbl_filter(function(l) return l:find("/cancel_merge_when_pipeline_succeeds -X POST", 1, true) end, vim.fn.readfile(temp .. "/glab.log"))
  end
  local auto = mr({ detailedMergeStatus = "CI_STILL_RUNNING", headPipeline = { status = "RUNNING" }, autoMergeEnabled = true })
  merge(auto, auto, "!5 is not merged by itself any more")
  assert(asked:find("!5 is set to auto-merge. Cancel that?", 1, true), asked)
  eq({ merges(), cancels() }, { 7, 1 })
  yes = 2
  answer({ auto })
  vim.cmd("Review")
  listed({ "    !5  ✓ reviewed  ↻ auto-merge  ● pipeline running  Better cart  (?)" })
  menu()
  assert(vim.tbl_contains(offered, "Cancel auto-merge"), vim.inspect(offered))
  keys("<C-S-m>")
  vim.wait(100)
  eq(cancels(), 1)
  local glab = io.open(temp .. "/bin/glab"):read("*a")
  write(temp .. "/bin/glab", (glab:gsub("echo '{}'", "echo '{\"status\":\"error\"}'")), true)
  yes = 1
  merge(auto, auto, "Auto-merge of !5 not canceled: it is not set any more")
  write(temp .. "/bin/glab", glab, true)

  -- The pipeline waits for a manual job: that is started first
  local function plays()
    return #vim.tbl_filter(function(l) return l:find("jobPlay", 1, true) end, vim.fn.readfile(temp .. "/glab.log"))
  end
  local function jobs(nodes)
    local old = answer
    answer = function(mrs)
      write(temp .. "/list.json", vim.json.encode({ data = { p1 = { mergeRequests = { nodes = mrs } }, mergeRequestSetDraft = { errors = {} }, jobPlay = { errors = {} },
        project = { mergeRequest = { approvalsLeft = 0, userPermissions = { canApprove = true, canMerge = true }, headPipeline = { jobs = { nodes = nodes } } } } } }))
    end
    return function() answer = old end
  end
  local draft_json = io.open(temp .. "/draft.json"):read("*a")
  write(temp .. "/draft.json", vim.json.encode({ data = { mergeRequestSetDraft = { errors = {} }, jobPlay = { errors = {} } } }))
  local cargo = { id = "gid://gitlab/Ci::Build/1", name = "test:cargo", allowFailure = false, canPlayJob = true }
  local deploy = { id = "gid://gitlab/Ci::Build/2", name = "deploy", allowFailure = true, canPlayJob = true }
  local manual = mr({ detailedMergeStatus = "CI_STILL_RUNNING", headPipeline = { status = "MANUAL" } })
  before, marked = merges(), mutations()
  back = jobs({ cargo, deploy })
  yes = 2
  merge(manual, manual, "!5 needs no approval")
  assert(asked:find("Start test:cargo, and let GitLab merge this into main when the pipeline passes?", 1, true) and not asked:find("deploy", 1, true), asked)
  vim.wait(100)
  eq(plays(), 0)
  offered = nil
  vim.ui.select = function(items, opts) offered = vim.tbl_map(opts.format_item, items) end
  keys("S")
  wait("menu", function() return offered end)
  vim.ui.select = ui_select
  eq({ offered[3], offered[4] }, { "Start the pipeline, and merge when it passes", "Start the pipeline (test:cargo)" })
  yes = 1
  merge(manual, manual, "Setting auto-merge for !5…")
  wait("started", function() return plays() == 1 end)
  vim.wait(100)
  eq(merges(), before) -- it does not run yet
  answer({ running })
  wait("set", function() return said("Started test:cargo. GitLab merges !5 when the pipeline passes") end)
  eq({ merges(), sent(), plays() }, { before + 1, later, 1 })
  local call = vim.iter(vim.fn.readfile(temp .. "/glab.log")):find(function(l) return l:find("jobPlay", 1, true) end)
  assert(vim.endswith(call, "-f id=gid://gitlab/Ci::Build/1"), call)
  back()
  back = jobs({ vim.tbl_extend("force", cargo, { canPlayJob = false }) })
  asked = nil
  merge(manual, manual, "you are not allowed to start test:cargo")
  eq({ asked, plays() }, { nil, 1 })
  back()

  -- A draft in a project that would merge it without a pipeline
  back = jobs({ cargo })
  local waiting = mr({ detailedMergeStatus = "DRAFT_STATUS", draft = true, headPipeline = { status = "MANUAL" } })
  merge(waiting, waiting, "Setting auto-merge for !5…")
  assert(asked:find("This is a draft. Mark it as ready, start test:cargo, and let GitLab merge it into main when", 1, true), asked)
  wait("marked", function() return mutations() == marked + 1 end)
  answer({ mr({ headPipeline = { status = "MANUAL" } }) })
  wait("started", function() return plays() == 2 end)
  eq(merges(), before + 1)
  answer({ running })
  wait("set", function() return said("GitLab merges !5 when the pipeline passes") end)
  eq({ merges(), sent() }, { before + 2, later })
  -- Meanwhile another job is there, that nobody was asked about
  local confirm_now = vim.fn.confirm
  vim.fn.confirm = function()
    back()
    back = jobs({ vim.tbl_extend("force", cargo, { name = "test:slow" }) })
    answer({ manual })
    return 1
  end
  merge(manual, manual, "Not merged, !5: test:slow waits too, and you were not asked about that")
  vim.fn.confirm = confirm_now
  eq({ merges(), plays() }, { before + 2, 2 })
  back()
  back = jobs({ cargo })
  -- Only starting it
  answer({ waiting })
  vim.cmd("Review")
  listed({ "    !5  ✓ reviewed  ◌ draft  Better cart  (?)" })
  local select = vim.ui.select
  vim.ui.select = function(items, _, cb)
    cb(vim.iter(items):find(function(item) return item[1] == "Start the pipeline (test:cargo)" end))
  end
  messages = {}
  keys("S")
  wait("started", function() return said("Started test:cargo of !5") end)
  eq(plays(), 3)
  back()
  -- A skipped one has no jobs, so it takes a new pipeline
  local skipped = mr({ detailedMergeStatus = "CI_MUST_PASS", headPipeline = { status = "SKIPPED" } })
  local function new_pipeline(want)
    answer({ skipped })
    vim.cmd("bwipeout! review://overview")
    vim.cmd("Review")
    listed({ "    !5  ✓ reviewed  ● pipeline must pass  Better cart  (?)" })
    vim.ui.select = function(items, _, cb)
      cb(vim.iter(items):find(function(item) return item[1] == "Start a new pipeline (the last one was skipped)" end))
    end
    messages = {}
    keys("S")
    wait(want, function() return said(want) end)
  end
  new_pipeline("Started a new pipeline for !5")
  local log = vim.fn.readfile(temp .. "/glab.log")
  assert(vim.iter(log):any(function(l) return vim.startswith(l, "api projects/acme%2fweb%2fshop/merge_requests/5/pipelines -X POST") end))
  answer({ running })
  listed({ "    !5  ✓ reviewed  ● pipeline running  Better cart  (?)" }) -- looks again by itself
  write(temp .. "/bin/glab", (glab:gsub("echo '{}'", "echo '{\"status\":\"skipped\"}'")), true)
  new_pipeline("No new pipeline for !5: it was skipped again")
  write(temp .. "/bin/glab", glab, true)
  vim.ui.select = select
  write(temp .. "/draft.json", draft_json)
  store.write(id .. "5", "reviewed", vim.empty_dict())
  vim.fn.delete(temp .. "/posts.log")
  answer({ -- as before, for the next picks
    { iid = "7", title = "Other", author = { name = "Ann" } }, { iid = "5", title = "Better cart", author = { name = "Bo" } },
  })
  vim.fn.confirm = confirm
  local calls = vim.tbl_filter(function(l) return l:find("mergeRequestSetDraft", 1, true) end, vim.fn.readfile(temp .. "/glab.log"))
  assert(vim.endswith(calls[#calls], "-f path=acme/web/shop -f iid=5 -F draft=false"), calls[#calls])

  write(temp .. "/list.json", "nonsense")
  vim.cmd("Review")
  wait("error", function() return vim.fn.search("Not up to date: GitLab gave no list", "nw") > 0 end)
  eq(#rows(), 1) -- what was there stays
  answer({}) -- it asks again by itself
  wait("no merge requests", function() return vim.fn.search("No open merge requests", "nw") > 0 end)
  vim.cmd("bwipeout")
end)

test("the overview lets GitLab look which ones can be merged, but not all the time", function()
  fake_wt("exit 1\n")
  local store = require("better-review.store")
  local function list(status, conflicts)
    write(temp .. "/list.json", vim.json.encode({ data = { p1 = { mergeRequests = { nodes = { { iid = "1", title = "T1", author = { name = "Ann" }, diffHeadSha = "x", detailedMergeStatus = status, conflicts = conflicts } } } } } }))
  end
  local function asked()
    return #vim.tbl_filter(function(l) return l:find("with_merge_status_recheck=true", 1, true) end, vim.fn.readfile(temp .. "/glab.log"))
  end
  local function has(text)
    return function() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find(text, 1, true) end
  end
  -- Nothing to look at: not asked
  store.write("rechecked", nil, vim.empty_dict())
  local before = asked()
  list("MERGEABLE")
  vim.cmd("Review")
  wait("ready", has("✓ ready"))
  eq(asked(), before)
  -- Asked once, and the answer comes up by itself
  list("UNCHECKED")
  vim.cmd("bwipeout review://overview")
  vim.cmd("Review")
  wait("asked", function() return asked() == before + 1 end)
  assert(has("◌ checking…")())
  list("CONFLICT", true)
  wait("conflicts", has("✗ conflicts"))
  -- Again only after some minutes
  list("UNCHECKED")
  vim.cmd("bwipeout review://overview")
  vim.cmd("Review")
  wait("list", has("◌ checking…"))
  vim.wait(300)
  eq(asked(), before + 1)
  store.write("rechecked", nil, { ["gitlab.example.com/acme/web/shop"] = os.time() - 301 })
  vim.cmd("bwipeout review://overview")
  vim.cmd("Review")
  wait("asked again", function() return asked() == before + 2 end)
  vim.cmd("bwipeout review://overview")
end)

test("the overview says what is approved, but not where nobody did it", function()
  fake_wt("exit 1\n")
  local function mr(iid, approved, by)
    return { iid = iid, title = "T" .. iid, author = { name = "Ann" }, diffHeadSha = "x", detailedMergeStatus = "MERGEABLE", approved = approved, approvedBy = { nodes = by } }
  end
  write(temp .. "/list.json", vim.json.encode({ data = { p1 = { mergeRequests = { nodes = { mr("1", true, { { id = "a" } }), mr("2", true, {}), mr("3", false, { { id = "a" } }) } } } } }))
  vim.cmd("Review")
  local want = {
    "    !1  ○ to review  ✓ approved    ✓ ready  T1  (Ann)",
    "    !2  ○ to review                ✓ ready  T2  (Ann)",
    "    !3  ○ to review  ● 1 approval  ✓ ready  T3  (Ann)",
  }
  wait("list", function() return vim.deep_equal(vim.tbl_filter(function(l) return l:find("^    !") end, vim.api.nvim_buf_get_lines(0, 0, -1, false)), want) end)
  vim.cmd("bwipeout review://overview")
end)

test("the overview switches to those that are merged or closed, and back", function()
  fake_wt("exit 1\n")
  local function answer(...)
    write(temp .. "/list.json", vim.json.encode({ data = { p1 = { mergeRequests = { nodes = vim.tbl_map(function(mr)
      return { iid = mr[1], title = mr[2], state = mr[3], author = { name = "Ann" }, diffHeadSha = "x", detailedMergeStatus = "MERGEABLE" }
    end, { ... }) } } } }))
  end
  local function rows()
    return vim.tbl_filter(function(l) return l:find("^    !") end, vim.api.nvim_buf_get_lines(0, 0, -1, false))
  end
  local function listed(want)
    wait("list: " .. vim.inspect(want), function() return vim.deep_equal(rows(), want) and vim.fn.getline(1):find("up to date", 1, true) ~= nil end)
  end
  local open_ones = { "    !8  ○ to review  ✓ ready  Eight  (Ann)", "    !9  ○ to review  ✓ ready  Nine  (Ann)" }
  answer({ "8", "Eight" }, { "9", "Nine" })
  vim.cmd("Review")
  listed(open_ones)
  assert(vim.fn.getline(2):find("Ctrl-t merged and closed", 1, true), vim.fn.getline(2))
  messages = {}
  vim.api.nvim_paste("5", true, -1)
  assert(said("5 is not in the list: not open, Ctrl-t shows the others"), vim.inspect(messages))
  vim.fn.search("Nine")
  local ui_open, opened = vim.ui.open, {}
  vim.ui.open = function(link) table.insert(opened, link) end
  keys("o")
  vim.cmd("1") -- no merge request on this line
  keys("o")
  keys("gp") -- on any line
  vim.ui.open = ui_open
  eq(opened, { "https://gitlab.example.com/acme/web/shop/-/merge_requests/9", "https://gitlab.example.com/acme/web/shop/-/pipelines" })
  vim.fn.search("Nine")

  local store = require("better-review.store")
  store.write("gitlab.example.com/acme/web/shop!5", "reviewed", { head = "x" })
  answer({ "27", "Seven", "closed" }, { "9", "Nine", "opened" }, { "5", "Five", "merged" })
  keys("<C-t>")
  assert(vim.fn.getline(1):find("Merged and closed merge requests · shop  ↻ loading…", 1, true), vim.fn.getline(1))
  local closed_ones = { "    !27  ○ not reviewed  ◌ closed  Seven  (Ann)", "    !5   ✓ reviewed      ◌ merged  Five  (Ann)" }
  listed(closed_ones)
  assert(line():find("!27", 1, true), line())
  local calls = vim.fn.readfile(temp .. "/glab.log")
  assert(calls[#calls]:find("state: all", 1, true), calls[#calls])
  vim.api.nvim_paste("https://gitlab.example.com/acme/web/shop/-/merge_requests/5/diffs", true, -1)
  assert(line():find("Five", 1, true), line())
  local ui_select, offered = vim.ui.select, nil
  vim.ui.select = function(items, opts) offered = vim.tbl_map(opts.format_item, items) end
  keys("S")
  vim.ui.select, messages = ui_select, {}
  eq(offered, { "Open the review", "Chapterize" })
  keys("<C-S-d>")
  keys("<C-S-m>")
  eq({ said("!5 is merged"), said("Not merged, !5 is not ready: ◌ merged") }, { true, true })
  local hide_drafts = vim.g.review_hide_drafts
  keys("<C-d>")
  eq(vim.g.review_hide_drafts, hide_drafts)
  keys("<CR>")
  wait("opened", function() return vim.fn.search("line ten", "nw") > 0 end)
  keys("q")
  listed(closed_ones)
  assert(line():find("Five", 1, true), line())

  answer({ "8", "Eight" }, { "9", "Nine" })
  keys("<C-t>")
  eq({ rows(), line() }, { open_ones, open_ones[2] }) -- at once, on the same line
  listed(open_ones)

  -- Merged and closed ones are kept for 5 minutes, also for the next nvim
  local shop = "gitlab.example.com/acme/web/shop"
  local function asked()
    return #vim.tbl_filter(function(call) return call:find("state: all", 1, true) ~= nil end, vim.fn.readfile(temp .. "/glab.log"))
  end
  local before = asked()
  answer({ "5", "Five", "merged" })
  keys("<C-t>")
  assert(vim.fn.getline(1):find("up to date", 1, true), vim.fn.getline(1))
  vim.wait(300)
  eq({ rows(), asked() }, { closed_ones, before })
  keys("<C-t>")
  answer({ "8", "Eight" }, { "9", "Nine" })
  listed(open_ones)
  local kept = store.read(shop, "closed")
  kept.at = kept.at - 301
  store.write(shop, "closed", kept)
  answer({ "5", "Five", "merged" })
  keys("<C-t>")
  eq(rows(), closed_ones) -- the old list until the new one is here
  listed({ "    !5  ✓ reviewed  ◌ merged  Five  (Ann)" })
  eq(asked(), before + 1)

  answer({ "8", "Eight" }) -- one is not open any more: the kept list lacks it
  keys("<C-t>")
  listed({ open_ones[1] })
  answer({ "9", "Nine", "merged" }, { "5", "Five", "merged" })
  keys("<C-t>")
  wait("the new one", function() return #rows() == 2 end)
  eq(asked(), before + 2)

  kept = store.read(shop, "closed")
  kept.outdated = true
  store.write(shop, "closed", kept)
  keys("<C-t>")
  answer({ "5", "Five", "merged" }) -- a late answer of one list does not get into the other
  keys("<C-t>")
  keys("<C-t>")
  vim.wait(300)
  assert(vim.fn.getline(1):find("Open merge requests", 1, true), vim.fn.getline(1))
  answer({ "8", "Eight" }, { "9", "Nine" })
  vim.cmd("Review") -- always starts with the open ones
  listed(open_ones)
  store.write("gitlab.example.com/acme/web/shop!5", "reviewed", vim.empty_dict())
  vim.cmd("bwipeout review://overview")
end)

test("stacks: what builds on what", function()
  local stacks = require("better-review.stacks")
  local function mr(iid, source, target, title)
    return { iid = iid, source = source, target = target, title = title or "T" }
  end
  local function told(mrs)
    local out = {}
    for iid, place in pairs(stacks.of(mrs)) do
      out[iid] = ("%s %d/%d %s %d"):format(place.stack.name, place.at, #place.stack.mrs, place.below and place.below.iid or "-", place.depth)
    end
    return out
  end
  -- In a row, in any order; the tag that all have is the name
  eq(told({ mr(9, "c", "b", "[X-3] [Fast] C"), mr(2, "a", "main", "[X-1] [Fast] A"), mr(5, "b", "a", "[X-2] [Fast] B"), mr(1, "z", "main") }),
    { [2] = "Fast 1/3 - 0", [5] = "Fast 2/3 2 0", [9] = "Fast 3/3 5 0" })
  -- Several on the same one: each with all that is on top of it
  eq(told({ mr(1, "me/a", "main"), mr(2, "b", "me/a"), mr(3, "c", "me/a"), mr(4, "d", "b") }), { "a 1/4 - 0", "a 2/4 1 1", "a 4/4 1 1", "a 3/4 2 1" })
  -- GitHub: not from a fork, a protected branch, or the default one
  local function source(extra)
    local answer = vim.json.encode({ data = { repository = { viewerDefaultMergeMethod = "MERGE", defaultBranchRef = { name = "main" }, pullRequests = { nodes = {
      vim.tbl_extend("force", { number = 1, title = "T", state = "OPEN", headRefName = "a", baseRefName = "b", reviewThreads = { nodes = {} } }, extra) } } } } })
    write(temp .. "/bin/gh", "#!/bin/sh\ncat <<'E'\n" .. answer .. "\nE\n", true)
    local got
    require("better-review.github").open_mrs({ { host = "github.com", path = "acme/shop", root = repo } }, function(answers) got = answers[1] end)
    wait("answer", function() return got end)
    return got.mrs[1].source
  end
  eq({ source({}), source({ isCrossRepository = true }) or "-", source({ headRefName = "main" }) or "-", source({ headRef = { branchProtectionRule = { id = "x" } } }) or "-" }, { "a", "-", "-", "-" })
  write(temp .. "/bin/gh", "#!/bin/sh\necho \"$@\" > " .. temp .. "/gh.log\ncat <<'E'\n" .. vim.json.encode({ data = { repository = { viewerDefaultMergeMethod = "MERGE",
    pullRequests = { nodes = { { number = 2, title = "Old", state = "MERGED", headRefOid = "x", baseRefName = "main" } } } } } }) .. "\nE\n", true)
  local old
  require("better-review.github").open_mrs({ { host = "github.com", path = "acme/shop", root = repo } }, function(answers) old = answers[1] end, true)
  wait("merged ones", function() return old end)
  eq({ old.mrs[1].iid, old.mrs[1].merge.state, old.mrs[1].open }, { 2, "merged", 0 })
  assert(table.concat(vim.fn.readfile(temp .. "/gh.log")):find("states: [MERGED, CLOSED]", 1, true))
  os.remove(temp .. "/bin/gh")
  -- One branch into two others, a fork or a protected branch (no source), and a circle
  eq(told({ mr(1, "a", "main"), mr(2, "a", "old"), mr(3, "b", "a") }), { "a 1/2 - 0", [3] = "a 2/2 1 0" })
  eq(told({ mr(1, nil, "main"), mr(2, "a", "dev") }), {})
  eq(told({ mr(1, "a", "b"), mr(2, "b", "a") }), {})
end)

test("a stack in the list, and from one to the next in a review", function()
  fake_wt("exit 1\n")
  local function answer(list)
    write(temp .. "/list.json", vim.json.encode({ data = { p1 = { mergeRequests = { nodes = vim.tbl_map(function(mr)
      return { iid = mr[1], sourceBranch = mr[2], targetBranch = mr[3], title = mr[4], sourceProjectId = 1, targetProjectId = mr[5] or 1, sourceBranchProtected = mr[6],
        author = { name = "Bo" }, diffHeadSha = "abc", detailedMergeStatus = mr[7] or "MERGEABLE" }
    end, list) } } } }))
  end
  local function shows(want)
    wait(want, function() return table.concat(vim.api.nvim_buf_get_lines(0, 2, -1, false), "\n") == want end)
  end
  local id = "gitlab.example.com/acme/web/shop!"
  require("better-review.store").write(id .. "30", "reviewed", { head = "abc" })
  answer({ { "33", "c", "b", "[Go] C", nil, nil, "BLOCKED_STATUS" }, { "34", "x", "main", "Alone" }, { "30", "a", "main", "[Go] A" }, { "31", "b", "a", "[Go] B" }, { "35", "main", "live", "Release", nil, true }, { "36", "x", "main", "Fork", 2 } })
  vim.cmd("Review")
  shows("\n    !34  ○ to review  ✓ ready  Alone  (Bo)\n    !35  ○ to review  ✓ ready  Release  (Bo)\n    !36  ○ to review  ✓ ready  Fork  (Bo)"
    .. "\n  ┌ Go · 3 merge requests · 1 reviewed · go on with !31\n  │ !30  ✓ reviewed   ✓ ready  A  (Bo)\n  │ !31  ○ to review  ✓ ready  B  (Bo)\n  └ !33  ○ to review           C  (Bo)")
  vim.fn.search("│ !31")
  keys("<CR>")
  local function at(want)
    wait(want, function() return (list_text():find(want, 1, true)) end)
    wait("diff on screen", function() return vim.fn.search("line ten", "nw") > 0 end)
  end
  at("stack: 2 of 3, on top of !30")
  local windows = #vim.api.nvim_tabpage_list_wins(0)
  keys("]s")
  at("stack: 3 of 3, on top of !31")
  eq(#vim.api.nvim_tabpage_list_wins(0), windows)
  messages = {}
  keys("]s")
  assert(said("the last merge request of the stack"))
  keys("[s")
  at("stack: 2 of 3")
  keys("[s")
  at("stack: 1 of 3")
  assert(not list_text():find("on top of", 1, true), list_text())
  keys("q") -- to the list, not to one of the others
  eq(vim.api.nvim_buf_get_name(0), "review://overview")
  eq(vim.b.snacks_main, true) -- a picker opens files here, not in the window of the sidebar
  eq(#vim.tbl_filter(function(buf) return vim.api.nvim_buf_get_name(buf):find("review://new/", 1, true) ~= nil end, vim.api.nvim_list_bufs()), 0)
  vim.cmd("bwipeout review://overview")
end)

test("the list: which Claude session made it", function()
  local logs = temp .. "/home/.claude-work/projects/shop/"
  vim.fn.mkdir(temp .. "/home/.claude-work/sessions", "p")
  local function link(iid, at, host)
    return ('{"type":"pr-link","prUrl":"https://%s/acme/web/shop/-/merge_requests/%d","timestamp":"%s"}'):format(host or "gitlab.example.com", iid, at)
  end
  local function log(id, lines)
    write(logs .. id .. ".jsonl", table.concat(lines, "\n") .. "\n")
  end
  log("one", { '{"type":"ai-title","aiTitle":"made up"}', '{"type":"custom-title","customTitle":"old name"}', '{"type":"custom-title","customTitle":"cart"}', link(5, "2026-01-02"), link(7, "2026-01-01") })
  log("two", { '{"type":"ai-title","aiTitle":"Other things"}', link(7, "2026-01-03"), link(12, "2026-01-01", "elsewhere.com"), '{"parentUuid":1,"text":"\\"type\\":\\"pr-link\\""}' })
  write(temp .. "/bin/claude", ("#!/bin/sh\n[ -n \"$CLAUDE_CONFIG_DIR\" ] || { echo '[]'; exit; }\necho '%s'\n"):format(vim.json.encode({
    { pid = 42, kind = "interactive", name = "cart renamed", sessionId = "one", cwd = repo, status = "busy" },
  })), true)
  local function answer(iids)
    write(temp .. "/list.json", vim.json.encode({ data = { p1 = { mergeRequests = { nodes = vim.tbl_map(function(iid)
      return { iid = iid, title = "T" .. iid, author = { name = "Bo" }, detailedMergeStatus = "MERGEABLE" }
    end, iids) } } } }))
  end
  local function has(want)
    wait(want, function()
      return table.concat(vim.api.nvim_buf_get_lines(0, 3, -1, false), "\n"):gsub("(!%d+ *)  [○●✓][^\n]-(T%d+)  %(Bo%)", "%1 %2") == want
    end)
  end
  answer({ "12", "7", "5" })
  vim.cmd("Review")
  has(" Other things  closed\n    !7  T7\n\n cart renamed  working\n    !5  T5\n\n no Claude session\n    !12 T12")

  -- Only what is new in a log is read. Half a line is not lost.
  local handle = assert(io.open(logs .. "one.jsonl", "a"))
  local line_7 = link(7, "2026-01-04")
  handle:write(line_7:sub(1, 30))
  handle:flush()
  vim.cmd("Review")
  vim.wait(100)
  handle:write(line_7:sub(31) .. "\n")
  handle:close()
  vim.cmd("Review")
  has(" cart renamed  working\n    !7  T7\n    !5  T5\n\n no Claude session\n    !12 T12")

  -- A stack that is not all from one session has a group of its own, with the sessions at the end
  write(temp .. "/list.json", vim.json.encode({ data = { p1 = { mergeRequests = { nodes = vim.tbl_map(function(mr)
    return { iid = mr[1], title = mr[2], sourceBranch = mr[2], targetBranch = mr[3], author = { name = "Bo" }, detailedMergeStatus = "MERGEABLE" }
  end, { { "12", "c", "a" }, { "7", "b", "a" }, { "5", "a", "main" } }) } } } }))
  vim.cmd("Review")
  wait("mixed stack", function()
    return table.concat(vim.api.nvim_buf_get_lines(0, 3, -1, false), "\n"):gsub("(!%d+) .-✓ ready  ", "%1 ") == "  ┌ a · 3 merge requests · 0 reviewed · start with !5"
      .. "\n  │ !5 a  (Bo)    cart renamed · working\n  │ !7 └ b  (Bo)  cart renamed · working\n  └ !12 └ c  (Bo)"
  end)
  answer({ "12", "7", "5" })
  vim.cmd("Review")
  has(" cart renamed  working\n    !7  T7\n    !5  T5\n\n no Claude session\n    !12 T12")

  -- gs shows its tab in Rex
  write(temp .. "/bin/ps", "#!/bin/sh\necho 'claude REX_BLOCK=block:b-1 A=b'\n", true)
  write(temp .. "/bin/rex", ([[#!/bin/sh
case "$1" in
  ls) echo '{"sessions":[{"session_id":"s1"}]}';;
  block) case "$2" in ls) echo '{"blocks":[{"block_id":"block:a","window_id":"window:a"},{"block_id":"block:b-1","window_id":"window:b"}]}';; *) echo '{"foreground":{"pid":42}}';; esac;;
  client) echo '{"clients":[{"client_id":"client:c0","info":{"kind":"other"}},{"client_id":"client:old","info":{"kind":"app"},"connection_state":"lost"},{"client_id":"client:c1","info":{"kind":"app"},"connection_state":"connected"}]}';;
  *) echo "$@" >> %s;;
esac
]]):format(temp .. "/jump.log"), true)
  local function jumps()
    return vim.uv.fs_stat(temp .. "/jump.log") and vim.fn.readfile(temp .. "/jump.log") or {}
  end
  messages = {}
  vim.fn.search("!12")
  keys("gs")
  assert(said("No Claude session"))
  vim.fn.search("!5")
  keys("gs")
  wait("jump", function() return #jumps() == 1 end)
  eq(jumps(), { "-C client:c1 do session.select session_id=s1 window_id=window:b" })

  -- / shows only what matches
  local function filter(text, ends)
    keys("/")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
    vim.api.nvim_exec_autocmds("TextChangedI", { buffer = 0 })
    keys(ends)
    eq(vim.api.nvim_win_get_config(0).relative, "")
  end
  vim.fn.search("!12")
  filter("RENAMED t5", "<CR>")
  has(" cart renamed  working\n    !5  T5")
  assert(line():find("!5", 1, true), line())
  assert(vim.fn.getline(1):find("filter: RENAMED t5  Esc shows all", 1, true), vim.fn.getline(1))
  filter("!12", "<CR>")
  has(" no Claude session\n    !12 T12")
  filter("!renamed ready", "<CR>")
  has(" no Claude session\n    !12 T12")
  filter("nonsense", "<CR>")
  has(" Nothing matches")
  keys("<CR>gs") -- on nothing
  filter("t7", "<CR>")
  keys("<Esc>")
  has(" cart renamed  working\n    !7  T7\n    !5  T5\n\n no Claude session\n    !12 T12")
  assert(line():find("!7", 1, true), line())
  filter("t5", "<Esc>")
  has(" cart renamed  working\n    !7  T7\n    !5  T5\n\n no Claude session\n    !12 T12")
  vim.fn.search("!5")

  -- The review says it too
  keys("<CR>")
  wait("session in the review", function() return list_text():find("session: cart renamed, working", 1, true) end)
  keys("gs")
  wait("jump", function() return #jumps() == 2 end)
  local agents, list = require("better-review.agents"), { { pid = 1, cwd = repo }, { pid = 42, cwd = "/x" } }
  agents.sort(list, { repo }, { pid = 42, name = "x" })
  eq(list[1].pid, 42)

  -- It is saved with the session of nvim, also from inside of a review
  vim.o.sessionoptions = "buffers,globals"
  wait("noted", function() return vim.g.ReviewOverview == 1 end)
  vim.cmd("mksession! " .. temp .. "/session.vim")
  keys("q")
  wait("the same line", function() return line():find("!5", 1, true) end)
  vim.cmd("enew")
  wait("noted", function() return vim.g.ReviewOverview == nil end)
  vim.cmd("mksession! " .. temp .. "/without.vim")
  vim.cmd("bwipeout review://overview")
  vim.cmd("source " .. temp .. "/without.vim")
  eq(vim.fn.bufnr("review://overview"), -1)
  vim.cmd("source " .. temp .. "/session.vim")
  eq(vim.api.nvim_buf_get_name(0), "review://overview")
  has(" cart renamed  working\n    !7  T7\n    !5  T5\n\n no Claude session\n    !12 T12")
  vim.cmd("bwipeout")
  for _, name in ipairs({ "claude", "rex", "ps" }) do
    os.remove(temp .. "/bin/" .. name)
  end
  vim.fn.delete(temp .. "/home/.claude-work", "rf")
  require("better-review.store").write("logs", nil, vim.empty_dict())
  vim.cmd.cd(repo)
end)

test("the list of all projects: from the settings and from Rex, and opening one there", function()
  local projects, list = {}, {}
  for _, name in ipairs({ "api", "blog", "cart", "docs", "edge", "font" }) do
    local dir = temp .. "/all/" .. name
    vim.fn.mkdir(dir, "p")
    sh(dir, "git", "init", "-qb", "main")
    sh(dir, "git", "remote", "add", "origin", "git@gitlab.example.com:acme/" .. name .. ".git")
    projects[name] = vim.uv.fs_realpath(dir)
  end
  sh(projects.api, "git", "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "x", "--allow-empty")
  sh(projects.api, "git", "worktree", "add", "-q", temp .. "/all/api-worktree", "-b", "other")
  local function mrs(...)
    return { mergeRequests = { nodes = vim.tbl_map(function(mr)
      return { iid = mr[1], title = mr[2], author = { name = "Bo" }, detailedMergeStatus = "MERGEABLE" }
    end, { ... }) } }
  end
  -- The tabs, then the setting. Four in one call: the fifth is p5 in the second one
  list = { p1 = mrs({ 5, "Five" }), p2 = mrs({ 7, "Seven" }, { 5, ("Long "):rep(60) }), p3 = vim.NIL, p4 = mrs({ 1, "One" }), p5 = mrs(), p6 = mrs() }
  write(temp .. "/list.json", vim.json.encode({ data = list }))

  local tabs = temp .. "/tabs"
  local function tab(block, program, dir)
    return table.concat({ block, "window:" .. block, "77", program, dir }, "\t")
  end
  write(tabs .. "1", table.concat({ tab("b3", "nvim", projects.cart), tab("b1", "zsh", temp .. "/all/api-worktree"), tab("b2", "claude", projects.api),
    tab("b4", "nvim", projects.cart), tab("b5", "zsh", temp) }, "\n") .. "\n")
  write(tabs .. "2", tab("b6", "nvim", projects.edge) .. "\n")
  write(temp .. "/bin/rex", ([[#!/bin/sh
case "$*" in
  "ls --json") echo '{"sessions":[{"session_id":"session:1","label":"Work"},{"session_id":"session:2"}]}';;
  *"session:1 "*tabs.lua) sleep 0.1; cat %s1;; # answers last
  *tabs.lua) cat %s2;;
  *new_tab.lua*) echo "$@" >> %s; printf 'session:1\twindow:new\n';;
  "client ls --json") echo '{"clients":[{"client_id":"c1","info":{"kind":"app"}}]}';;
  *) echo "$@" >> %s;;
esac
]]):format(tabs, tabs, temp .. "/rex.log", temp .. "/rex.log"), true)
  local function told()
    local ok, lines = pcall(vim.fn.readfile, temp .. "/rex.log")
    os.remove(temp .. "/rex.log")
    return ok and lines or {}
  end
  local function names()
    local out = {}
    require("better-review.projects").find(function(err, repos)
      eq(err, nil)
      out = vim.tbl_map(function(r) return vim.fs.basename(r.path) .. (r.root == projects[vim.fs.basename(r.path)] and "" or " in " .. r.root) end, repos)
    end)
    wait("projects", function() return #out > 0 end)
    return out
  end
  vim.g.review_projects = { projects.font, projects.blog, projects.docs, temp .. "/not there", projects.font .. "/" }
  vim.env.REX_BLOCK = nil
  eq(names(), { "font", "blog", "docs" })
  vim.env.REX_BLOCK = "b0"
  eq(names(), { "cart", "api", "edge", "font", "blog", "docs" }) -- a worktree is not a project of its own

  local function text()
    return table.concat(vim.api.nvim_buf_get_lines(0, 2, -1, false), "\n")
  end
  vim.cmd("Review all")
  wait("all", function() return text():find("Nothing open: blog, docs", 1, true) and not vim.fn.getline(1):find("loading", 1, true) end)
  assert(text():find("^\n cart  1\n    !5  .-Five  %(Bo%)\n\n api  2\n    !7  .-Seven  %(Bo%)\n    !5  .-Long Lo.-…  %(Bo%)\n\n edge\n GitLab gave no list.-\n\n font  1\n    !1 .-\n\n Nothing open: blog, docs$"), text())
  for _, l in ipairs(vim.api.nvim_buf_get_lines(0, 2, -1, false)) do
    assert(vim.fn.strdisplaywidth(l) <= vim.api.nvim_win_get_width(0), l)
  end
  assert(line():find("Five", 1, true), line())

  -- What the first call brings is shown while the second one is still on its way
  local glab = table.concat(vim.fn.readfile(temp .. "/bin/glab"), "\n")
  write(temp .. "/bin/glab", (glab:gsub("^#!/bin/sh\n", function(first)
    return first .. ('case "$*" in *p5=*) while [ ! -e %s/go ]; do sleep 0.05; done;; esac\n'):format(temp)
  end)), true)
  list.p1 = mrs({ 5, "Five is new" })
  write(temp .. "/list.json", vim.json.encode({ data = list }))
  vim.cmd("bwipeout | Review all")
  wait("the first call", function() return text():find("Five is new", 1, true) end)
  assert(vim.fn.getline(1):find("loading the new one… 1 of 2 requests done", 1, true), vim.fn.getline(1))
  write(temp .. "/go", "")
  wait("the second call", function() return not vim.fn.getline(1):find("loading", 1, true) end)
  write(temp .. "/bin/glab", glab, true)
  list.p1 = mrs({ 5, "Five" })
  write(temp .. "/list.json", vim.json.encode({ data = list }))

  -- A row above the window that comes later does not push the first lines out
  vim.cmd("bwipeout")
  local scrolloff = vim.o.scrolloff
  vim.o.scrolloff = 4
  vim.cmd("Review all")
  wait("the first one", function() return line():find("Five", 1, true) end)
  vim.fn.winrestview({ topline = 3 }) -- as nvim does it on a real screen with 'splitkeep'
  assert(line():find("Five", 1, true), "it does not move the cursor")
  eq(vim.fn.line("w0"), 3)
  vim.api.nvim_exec_autocmds("WinResized", {})
  eq(vim.fn.line("w0"), 1)
  assert(line():find("Five", 1, true), line())
  vim.api.nvim_win_set_cursor(0, { 4, 0 }) -- on the name of the project: pushed there by a tiny window
  vim.api.nvim_exec_autocmds("VimResized", {})
  assert(line():find("Five", 1, true), line())
  vim.o.scrolloff = scrolloff
  wait("all", function() return text():find("Nothing open: blog, docs", 1, true) and not vim.fn.getline(1):find("loading", 1, true) end)

  -- gp opens the pipelines of the project the cursor is in
  local ui_open, opened = vim.ui.open, {}
  vim.ui.open = function(link) table.insert(opened, vim.fs.basename(vim.fs.dirname(vim.fs.dirname(link)))) end
  vim.fn.search("Seven")
  keys("gp")
  vim.fn.search("^ cart")
  keys("gp")
  vim.cmd("1")
  keys("gp")
  vim.ui.open = ui_open
  eq(opened, { "api", "cart" })
  assert(said("No project on this line"))

  -- The same number in two projects: the cursor stays on its own
  vim.fn.search("Five")
  keys("<C-d>")
  keys("<C-d>")
  assert(line():find("Five", 1, true), line())
  keys("/")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "cart" })
  vim.api.nvim_exec_autocmds("TextChangedI", { buffer = 0 })
  keys("<CR>")
  assert(text():find("^\n cart  1\n[^\n]+Five  %(Bo%)$"), text())
  keys("<Esc>")

  -- A pasted link or number: the cursor goes there
  local link = "https://gitlab.example.com/acme/%s/-/merge_requests/%d"
  vim.api.nvim_paste(link:format("font", 1) .. "/diffs", true, -1)
  assert(line():find("One", 1, true), line())
  vim.api.nvim_paste(link:format("api", 5):sub(1, 20), true, 1) -- in parts
  vim.api.nvim_paste(link:format("api", 5):sub(21) .. "\n", true, 3)
  assert(line():find("Long", 1, true), line())
  vim.api.nvim_paste("5", true, -1) -- in two projects: the next one
  assert(line():find("Five", 1, true), line())
  vim.api.nvim_paste("!5", true, 3)
  assert(line():find("Long", 1, true), line())
  vim.fn.setreg('"', "7")
  keys("p")
  assert(line():find("Seven", 1, true), line())
  messages = {}
  vim.api.nvim_paste("hello", true, -1)
  vim.api.nvim_paste("99", true, -1)
  assert(said("no link or number"), vim.inspect(messages))
  wait("not there", function() return said("99 is not in the list") end) -- first it waits for what is still loading
  assert(line():find("Seven", 1, true), line())
  keys("/")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "cart" })
  vim.api.nvim_exec_autocmds("TextChangedI", { buffer = 0 })
  keys("<CR>")
  vim.api.nvim_paste("99", true, -1)
  assert(not text():find("One", 1, true), "the filter stays if it finds nothing")
  vim.api.nvim_paste("1", true, -1) -- hidden by the filter
  assert(line():find("One", 1, true), line())
  vim.cmd("enew") -- elsewhere it still pastes
  vim.api.nvim_paste("5", true, -1)
  eq(line(), "5")
  vim.cmd("bwipeout! | Review all")

  -- No nvim runs in it: a new tab. In the session of the settings, or the one of this nvim
  told()
  vim.fn.search("One")
  keys("<CR>")
  wait("new tab", function() return vim.fn.filereadable(temp .. "/rex.log") == 1 and #vim.fn.readfile(temp .. "/rex.log") == 2 end)
  lines = told()
  assert(lines[1]:find("^do /.*/rex/new_tab.lua cwd=" .. vim.pesc(projects.font) .. " input=nvim '%+Review 1'$"), lines[1])
  eq(lines[2], "-C c1 do session.select session_id=session:1 window_id=window:new")
  vim.g.review_rex_session = "nobody"
  messages = {}
  keys("<CR>")
  wait("no such session", function() return said("no Rex session named nobody") end)
  vim.g.review_rex_session = "Work"
  keys("<CR>")
  wait("new tab", function() return vim.fn.filereadable(temp .. "/rex.log") == 1 and #vim.fn.readfile(temp .. "/rex.log") == 2 end)
  assert(vim.startswith(told()[1], "do -s session:1 /"))

  -- An nvim runs in it: that one is asked
  local peers = vim.fn.serverlist
  write(temp .. "/bin/nvim", "#!/bin/sh\ncase \"$*\" in\n*nvim.12.0*REX_BLOCK*) echo b9 ;;\n*nvim.78.0*REX_BLOCK*) echo b3 ;;\n*REX_BLOCK*) exit 1 ;;\n"
    .. "*) echo \"nvim $@\" >> " .. temp .. "/rex.log ;;\nesac\n", true)
  vim.fn.serverlist = function() return { "/run/x/nvim.12.0", "/run/x/nvim.gone.0", "/run/x/nvim.78.0" } end
  vim.fn.search("Five")
  keys("<CR>")
  wait("asked", function() return vim.fn.filereadable(temp .. "/rex.log") == 1 and #vim.fn.readfile(temp .. "/rex.log") == 2 end)
  lines = told()
  assert(lines[1]:find("nvim --server /run/x/nvim.78.0 --remote-expr", 1, true) and lines[1]:find("https://gitlab.example.com/acme/cart/-/merge_requests/5", 1, true), lines[1])
  eq(lines[2], "-C c1 do session.select session_id=session:1 window_id=window:b3")

  -- In the background: it is asked too, but not shown
  messages = {}
  keys("<S-CR>")
  wait("opened there", function() return said("Opened !5 in the nvim of cart") end)
  lines = told()
  eq(#lines, 1)
  assert(lines[1]:find('command(_A, false, true)', 1, true) and lines[1]:find("merge_requests/5", 1, true), lines[1])

  -- Two of a project without nvim: one new tab, and the second one goes to the nvim in there
  local before_tabs = vim.fn.readfile(tabs .. "2")
  vim.fn.search("Seven")
  keys("<S-CR>")
  vim.fn.search("Long")
  keys("<S-CR>")
  wait("new tab", function() return vim.fn.filereadable(temp .. "/rex.log") == 1 end)
  write(tabs .. "2", tab("b9", "nvim", projects.api) .. "\n")
  wait("both", function() return said("Opened !7 in the nvim of api") and said("Opened !5 in the nvim of api") end)
  lines = told()
  eq(#lines, 2)
  assert(lines[1]:find("new_tab.lua", 1, true) and lines[1]:find("Review 7", 1, true), lines[1])
  assert(lines[2]:find("nvim.12.0", 1, true) and lines[2]:find("api/-/merge_requests/5", 1, true), lines[2])
  vim.fn.writefile(before_tabs, tabs .. "2")

  -- Next time the last list is there at once
  vim.cmd("bwipeout")
  local store = require("better-review.store")
  local saved = store.read("projects")
  for _, project in ipairs(saved.list) do
    project.at = project.mrs and os.time({ year = 2020, month = 5, day = 4, hour = 13, min = 7 })
  end
  store.write("projects", nil, saved)
  vim.cmd("Review")
  vim.cmd("Review all")
  assert(text():find("Seven", 1, true), text())
  assert(vim.fn.getline(1):find("↻ old list from 04 May 13:07, loading the new one…", 1, true), vim.fn.getline(1))
  wait("one is missing", function() return vim.fn.getline(1):find("✗ not up to date, list from 04 May 13:07", 1, true) end)
  list.p3 = mrs({ 8, "Brand new" })
  write(temp .. "/list.json", vim.json.encode({ data = list }))
  vim.cmd("Review all")
  wait("loading", function() return vim.fn.getline(1):find("loading", 1, true) end)
  vim.api.nvim_paste("8", true, -1) -- not in the old list: it waits for the new one
  wait("jump", function() return line():find("Brand new", 1, true) end)
  wait("up to date", function() return vim.fn.getline(1):find("✓ up to date, %d+:%d+") end)

  -- Without Rex it opens here
  vim.env.REX_BLOCK = nil
  vim.fn.search("One")
  keys("<CR>")
  assert(list_text():find("!1", 1, true), list_text())
  keys("q")
  eq(vim.api.nvim_buf_get_name(0), "review://overview")

  vim.cmd("bwipeout")
  vim.fn.serverlist = peers
  vim.g.review_projects, vim.g.review_rex_session = nil, nil
  for _, name in ipairs({ "rex", "nvim" }) do
    os.remove(temp .. "/bin/" .. name)
  end
  vim.cmd.cd(repo)
end)

test("nvim +Review 5: on top of the session a config loads at the start", function()
  fake_wt("exit 1\n")
  write(temp .. "/start.vim", "cd " .. repo .. "\nsilent! %bwipeout\nedit src/cart.lua\ndoautoall SessionLoadPost\n")
  local out = vim.system({ vim.v.progpath, "--clean", "--headless", "--cmd", "set rtp^=" .. root, "+Review 5", "+source " .. temp .. "/start.vim",
    "+lua vim.wait(3000, function() return vim.fn.search('line ten', 'nw') > 0 end) io.stdout:write(vim.api.nvim_buf_get_name(0), ' ', vim.fn.bufexists('src/cart.lua'))", "+qa!" },
    { cwd = repo, timeout = 10000 }):wait().stdout
  assert(out:find("^review://new/%d+ 1$"), out)
end)

test("after :restart only the empty tabs of the session are closed", function()
  vim.cmd("tabonly | enew")
  eq(#vim.api.nvim_list_tabpages(), 1)
  require("better-review").close_empty_tabs()
  eq(#vim.api.nvim_list_tabpages(), 1) -- never the last one
  vim.cmd("edit " .. temp .. "/some-file | tabnew")
  require("better-review").close_empty_tabs()
  eq(#vim.api.nvim_list_tabpages(), 1)
  eq(vim.fs.basename(vim.api.nvim_buf_get_name(0)), "some-file")
end)

test("a folder that was deleted does not keep its branch: git forgets it, but none that is there", function()
  local gone, there = temp .. "/gone", temp .. "/there"
  local function add(path, branch) sh(repo, "git", "worktree", "add", "-q", path, "-b", branch, head) end
  add(gone, "gone-one")
  add(there, "there-one")
  add(temp .. "/other", "other-one")
  vim.uv.fs_rename(gone, temp .. "/moved")
  vim.uv.fs_rename(temp .. "/other", temp .. "/moved-too")
  fake_wt("echo 'no folder' >&2; exit 1\n")
  local function look(branch)
    local err
    require("better-review.git").worktree(repo, "mr:5", ("0"):rep(40), branch, function(e) err = e end)
    wait("answer", function() return err end)
    return err, sh(repo, "git", "worktree", "list", "--porcelain")
  end
  local err, list = look("there-one")
  assert(err:find("no folder", 1, true) and list:find("gone-one", 1, true) and list:find("there-one", 1, true), list)
  err, list = look("gone-one")
  assert(err:find("no folder", 1, true) and not list:find("gone-one", 1, true) and list:find("there-one", 1, true) and list:find("other-one", 1, true), list)
  assert(sh(repo, "git", "branch", "--list", "gone-one"):find("gone-one", 1, true)) -- the branch stays
  sh(repo, "git", "worktree", "remove", "--force", there)
  sh(repo, "git", "worktree", "remove", temp .. "/other")
  sh(repo, "git", "branch", "-q", "-D", "gone-one", "there-one", "other-one")
end)

test("a failing wt only costs gd", function()
  fake_wt("echo 'hook needs approval' >&2; exit 1\n")
  open("5")
  wait("failure shown", function()
    return list_text():find("folder: failed") ~= nil
  end)
  assert(said("hook needs approval"))
  vim.fn.search("line ten")
  messages = {}
  keys("gd")
  assert(said("hook needs approval"))
  keys("q")
  eq(#vim.api.nvim_list_tabpages(), 1)
end)

test("makes the folder with wt, without running or approving commands of the project", function()
  fake_wt(('git -C "$2" worktree add -q "%s" feature >&2\necho \'{"action":"created","path":"%s"}\'\n'):format(worktree, worktree))
  open("https://gitlab.example.com/acme/web/shop/-/merge_requests/5")
  wait("folder", function()
    return list_text():find("folder: ready") ~= nil
  end)
  local calls = vim.fn.readfile(temp .. "/wt.log")
  eq(calls[#calls], ("-C %s switch mr:5 --no-cd --no-hooks --format json"):format(vim.uv.fs_realpath(repo)))
  keys("q")
  open("5") -- finds the folder by its commit now
  wait("folder", function()
    return list_text():find("folder: ready") ~= nil
  end)
  eq(#vim.fn.readfile(temp .. "/wt.log"), #calls)
end)

test("both halves stay together, and moving works", function()
  keys("gg}")
  eq(line(), "link [T]")
  keys("3}")
  eq(line(), "src/added.lua [A]")
  keys("{")
  eq(line(), "no_newline.txt [M]")
  keys("/line ten<CR>")
  eq(line(), "line ten")
  local lnum = vim.fn.line(".")
  keys("<Tab><Tab>") -- list, then the old half
  eq({ line(), vim.fn.line(".") }, { "line 10", lnum })
  keys(")")
  eq(line(), "line 50")
  keys("<Tab>(")
  eq(line(), "line ten")
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.bo[buf].filetype == "review" then
      eq(vim.api.nvim_buf_line_count(buf), vim.fn.line("$"))
    end
  end
end)

---Mouse and WinScrolled need a real screen: a second nvim
---@return integer channel, fun(code: string, ...): any lua, fun() stop
local function second_nvim()
  local socket = vim.fn.tempname() .. ".sock"
  local job = vim.fn.jobstart({ vim.v.progpath, "--clean", "--listen", socket }, {
    pty = true, width = 160, height = 40, env = { TERM = "xterm-256color" },
  })
  wait("second nvim", function()
    return vim.uv.fs_stat(socket) ~= nil
  end)
  local child = vim.fn.sockconnect("pipe", socket, { rpc = true })
  local function lua(code, ...)
    return vim.rpcrequest(child, "nvim_exec_lua", code, { ... })
  end
  return child, lua, function()
    vim.fn.chanclose(child)
    vim.fn.jobstop(job)
  end
end

test("a click in the file list goes to the file, or closes the folder", function()
  local child, lua, stop = second_nvim()
  lua([=[
    vim.opt.rtp:prepend(...)
    vim.o.mouse = "a"
    view = require("better-review.view").open("test", {})
    local files = {}
    for i, path in ipairs({ "a.lua", "dir/b.lua", "dir/c.lua" }) do
      files[i] = { path = path, old_path = path, status = "M", added = 0, removed = 0, binary = true, old_lines = {}, new_lines = {}, hunks = {}, changes = {} }
    end
    view:show(files)
    vim.api.nvim_set_current_win(view.win.new)
  ]=], root)
  local top = lua("return vim.fn.getwininfo(view.win.files)[1].winrow") -- 0-based: the first item
  local function click(row, times)
    for _ = 1, times or 1 do
      vim.rpcrequest(child, "nvim_input_mouse", "left", "press", "", 0, row, 6)
      vim.rpcrequest(child, "nvim_input_mouse", "left", "release", "", 0, row, 6)
    end
  end
  local function state()
    return lua([=[
      local win = vim.api.nvim_get_current_win()
      return { win == view.win.new and "new" or "files", vim.api.nvim_get_current_line(), #view.items, vim.fn.mode() }
    ]=])
  end
  local function becomes(want)
    local ok = vim.wait(3000, function()
      return vim.deep_equal(state(), want)
    end, 10)
    if not ok then
      eq(state(), want)
    end
  end
  click(top + 2) -- the list: a.lua, dir/, b.lua, c.lua
  becomes({ "new", "dir/b.lua [M]", 4, "n" })
  click(top + 3, 2)
  becomes({ "new", "dir/c.lua [M]", 4, "n" })
  click(top + 1)
  becomes({ "files", " ▶ dir/", 2, "n" })
  click(top)
  becomes({ "new", "a.lua [M]", 2, "n" })
  click(top + 10) -- below the list: nothing opens
  becomes({ "files", " ▶ dir/", 2, "n" })
  stop()
end)

test("moving in the file list shows the file under the cursor, if the setting is on", function()
  local child, lua, stop = second_nvim()
  lua([=[
    vim.opt.rtp:prepend(...)
    view = require("better-review.view").open("test", { { "n", "<C-o>", function(v) v:go_back() end, "" } })
    local files = {}
    for i, path in ipairs({ "a.lua", "dir/b.lua", "dir/c.lua", "d.lua" }) do
      files[i] = { path = path, old_path = path, status = "A", added = 2, removed = 0, old_lines = {}, new_lines = { "1 " .. path, "2 " .. path },
        hunks = { { old = 1, old_n = 0, new = 1, new_n = 2 } }, changes = { { old = 1, old_n = 0, new = 1, new_n = 2 } } }
    end
    view:show(files)
    vim.api.nvim_set_current_win(view.win.new)
  ]=], root)
  ---Presses keys, and says where the code is then, and in which window the cursor
  local function press(input, want)
    vim.rpcrequest(child, "nvim_input", input)
    local got
    vim.wait(2000, function()
      got = lua([=[
        local win = vim.api.nvim_get_current_win()
        return { vim.api.nvim_buf_get_lines(view.buf.new, vim.api.nvim_win_get_cursor(view.win.new)[1] - 1, vim.api.nvim_win_get_cursor(view.win.new)[1], false)[1],
          win == view.win.files and vim.trim(vim.api.nvim_get_current_line()) or "code" }
      ]=])
      return vim.deep_equal(got, want)
    end, 10)
    eq({ input, got }, { input, want })
  end
  press("/2 dir.b<CR>", { "2 dir/b.lua", "code" })
  local function to_list() lua("vim.api.nvim_set_current_win(view.win.files)") end
  local function to_code() lua("vim.api.nvim_set_current_win(view.win.new)") end
  to_list()
  press("", { "2 dir/b.lua", "▢ A b.lua" })
  to_code()
  for i, side in ipairs({ "new", "old", "new", "old" }) do -- the half where Ctrl-o is pressed
    if i == 3 then
      lua("view:toggle_one_file()")
    end
    to_list()
    press("", { "2 dir/b.lua", "▢ A b.lua" }) -- only coming there moves nothing
    press("j", { "dir/c.lua [A]", "▢ A c.lua" })
    press("j", { "d.lua [A]", "▢ A d.lua" })
    press("k", { "dir/c.lua [A]", "▢ A c.lua" })
    press("k", { "dir/b.lua [A]", "▢ A b.lua" })
    press("k", { "dir/b.lua [A]", "▼ dir/" }) -- a folder: stays
    press("k", { "a.lua [A]", "▢ A a.lua" })
    lua("vim.api.nvim_set_current_win(view.win[...])", side)
    press("<C-o>", { "2 dir/b.lua", "code" }) -- one step back for all of it
  end
  stop()
end)

test("a jump keeps both sides together", function()
  local child, lua, stop = second_nvim()
  lua([=[
    vim.opt.rtp:prepend(...)
    vim.o.scrolloff = 4
    -- What snacks.nvim sees when it decides, as it is there before the review
    vim.api.nvim_create_autocmd("WinScrolled", { callback = function()
      animated = vim.b[view.buf.new].snacks_scroll ~= false
    end })
    view = require("better-review.view").open("test", {
      { "n", "}", function(v) v:jump("file", 1) end, "" },
      { "n", ")", function(v) v:jump("change", 1) end, "" },
    })
    local files = {}
    for i = 1, 60 do
      local path = i .. ".lua"
      files[i] = { path = path, old_path = path, status = "M", added = 0, removed = 0, binary = true, old_lines = {}, new_lines = {}, hunks = {}, changes = {} }
    end
    view:show(files)
    vim.api.nvim_set_current_win(view.win.new)
  ]=], root)
  for _, key in ipairs({ "\4", "\4", "\21", "}", "}", "}" }) do
    vim.rpcrequest(child, "nvim_input", key)
    vim.wait(100)
    local top = lua("return { vim.fn.getwininfo(view.win.old)[1].topline, vim.fn.getwininfo(view.win.new)[1].topline }")
    eq(top[1], top[2])
  end
  eq(lua("return animated"), true)
  eq(lua("return vim.fn.line('.') - vim.fn.line('w0')"), 4) -- a file: at the top
  -- A change lands a third down, also when it was on the screen already
  local function row_on_screen()
    vim.wait(100)
    return lua("return vim.fn.line('.') - vim.fn.line('w0')")
  end
  lua("view.rows[vim.fn.line('.') + 10].change = true")
  vim.rpcrequest(child, "nvim_input", ")")
  eq(row_on_screen(), lua("return math.floor(vim.api.nvim_win_get_height(0) / 3)"))
  lua("view:go(#view.rows - 60, #view.rows - 60)")
  vim.wait(100)
  eq(lua("return { animated, vim.b[view.buf.new].snacks_scroll }"), { false, true }) -- only that long jump
  stop()
end)

test("the file list does not follow an animation on its way", function()
  local view = require("better-review.view").open("test", {})
  local files = {}
  for i = 1, 5 do
    local path = i .. ".lua"
    files[i] = { path = path, old_path = path, status = "M", added = 0, removed = 0, binary = true, old_lines = {}, new_lines = {}, hunks = {}, changes = {} }
  end
  view:show(files)
  view:jump("file", 3)
  local target, seen = view.current, {}
  local track = view.track
  view.track = function(self, lnum)
    table.insert(seen, self.rows[lnum].file.path)
    return track(self, lnum)
  end
  local last = vim.fn.line(".")
  vim.wo.virtualedit = "all" -- as snacks.nvim does until it is there
  for lnum = 1, last do
    vim.api.nvim_win_set_cursor(0, { lnum, 0 })
    view:follow_cursor()
    vim.wait(20)
  end
  vim.wo.virtualedit = ""
  vim.wait(60)
  eq(view.current, target)
  eq(seen, { target.path })
  view:close()
  open("5") -- it was behind this one
end)

test("scrolling the side without the cursor moves both", function()
  local child, lua, stop = second_nvim()
  lua([=[
    vim.opt.rtp:prepend(...)
    vim.o.scrolloff = 4
    view = require("better-review.view").open("test", {})
    for _, name in ipairs({ "old", "new" }) do
      local lines = {}
      for i = 1, 300 do
        lines[i] = i % 3 == 0 and ("x"):rep(200) or "short"
      end
      vim.bo[view.buf[name]].modifiable = true
      vim.api.nvim_buf_set_lines(view.buf[name], 0, -1, false, lines)
    end
  ]=], root)
  for i, side in ipairs({ "old", "new" }) do
    local column = lua([=[
      local side = ...
      vim.o.mouse = "a"
      vim.api.nvim_set_current_win(view.win[side == "old" and "new" or "old"])
      return vim.api.nvim_win_get_position(view.win[side])[2] + 10
    ]=], side)
    for _ = 1, 20 do
      vim.rpcrequest(child, "nvim_input_mouse", "wheel", "down", "", 0, 20, column)
    end
    local topline = 20 * 3 * i + 1
    wait("both sides together after scrolling " .. side, function()
      return vim.deep_equal({ topline, topline }, lua([=[
        return { vim.fn.getwininfo(view.win.old)[1].topline, vim.fn.getwininfo(view.win.new)[1].topline }
      ]=]))
    end)
  end
  stop()
end)

test("the line above a file has no gap, also with a long path and after scrolling", function()
  local view = require("better-review.view").open("test", {})
  local long = ("d"):rep(70) .. "/end.lua"
  local files = {}
  for i, path in ipairs({ "a.lua", long, "z.lua" }) do
    files[i] = { path = path, old_path = path, status = "M", added = 0, removed = 0, binary = true, old_lines = {}, new_lines = {}, hunks = {}, changes = {} }
  end
  view:show(files)
  local function screen(row)
    vim.cmd("redraw")
    local text = ""
    for col = vim.fn.getwininfo(view.win.old)[1].wincol, vim.o.columns do
      text = text .. vim.fn.screenstring(row, col)
    end
    return text
  end
  local top = vim.fn.getwininfo(view.win.old)[1].winrow + 1
  local width = vim.fn.strcharlen(screen(top))
  local function rule(path)
    local text = "  ════ " .. path .. " [M] "
    return text .. ("═"):rep(width - vim.fn.strcharlen(text))
  end
  eq(screen(top), rule("a.lua"))
  assert(screen(top + 1):find("│", 1, true), "the other rows keep the divider")
  -- The path goes on in the new half
  eq(screen(top + 3), rule(long))
  view:close()
  open("5") -- it was behind this one
end)

---Windows of the current tab page from left to right, by what they show
local function layout()
  local wins = vim.tbl_filter(function(win)
    return vim.api.nvim_win_get_config(win).relative == ""
  end, vim.api.nvim_tabpage_list_wins(0))
  table.sort(wins, function(a, b)
    local pa, pb = vim.api.nvim_win_get_position(a), vim.api.nvim_win_get_position(b)
    return pa[1] == pb[1] and pa[2] < pb[2] or pa[1] < pb[1]
  end)
  return table.concat(vim.tbl_map(function(win)
    local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
    return name:match("^review://(%a+)") or vim.fs.basename(name)
  end, wins), " ")
end
local function becomes(want)
  vim.wait(1000, function()
    return layout() == want
  end, 5)
  vim.wait(30) -- and stays like that
  eq(layout(), want)
end

test("the review is shown, left and moved like a file", function()
  vim.cmd("edit " .. temp .. "/code.txt")
  becomes("code.txt")
  open("5")
  becomes("files old new")
  keys("gg/line ten<CR>")
  local review, position = vim.api.nvim_get_current_buf(), vim.fn.winsaveview()
  local function same_place()
    local now = vim.fn.winsaveview()
    eq({ now.lnum, now.topline }, { position.lnum, position.topline })
  end

  vim.cmd("buffer code.txt")
  becomes("code.txt")
  eq({ vim.wo.scrollbind, vim.wo.winbar }, { false, "" })
  open("5") -- comes back to it
  becomes("files old new")
  same_place()

  -- A file opened from the file list gets the whole place
  keys("<Tab>")
  vim.cmd("buffer code.txt")
  becomes("code.txt")
  vim.cmd("buffer " .. review)
  becomes("files old new")

  -- A split of any part is a split of the review
  for _, to_part in ipairs({ "", "<Tab>", "<Tab><Tab>" }) do
    keys(to_part)
    vim.cmd("rightbelow vsplit")
    becomes("files old new code.txt")
    eq(vim.fs.basename(vim.api.nvim_buf_get_name(0)), "code.txt")
    vim.cmd("close")
    becomes("files old new")
    vim.cmd("rightbelow split")
    becomes("files old new code.txt")
    eq(vim.api.nvim_win_get_width(0), vim.o.columns)
    vim.cmd("close")
    becomes("files old new")
    vim.api.nvim_set_current_win(vim.fn.bufwinid(review))
  end
  keys("gg/line ten<CR>") -- nvim scrolls when a split makes a window less high
  position = vim.fn.winsaveview()

  -- Into another window; the widths of the others stay
  vim.cmd("rightbelow vsplit")
  becomes("files old new code.txt")
  local right = vim.api.nvim_get_current_win()
  vim.cmd("vertical resize 100")
  local left = vim.fn.bufwinid(review)
  vim.api.nvim_win_set_buf(right, review)
  vim.api.nvim_win_set_buf(left, vim.fn.bufnr("code.txt"))
  becomes("code.txt files old new")
  eq(vim.api.nvim_win_get_width(left), vim.o.columns - 101)
  vim.api.nvim_set_current_win(right)
  same_place()
  vim.cmd("buffer code.txt")
  becomes("code.txt code.txt")
  eq(vim.api.nvim_win_get_width(left), vim.o.columns - 101)
  vim.cmd("buffer " .. review .. " | wincmd h | close")
  becomes("files old new")
  vim.api.nvim_set_current_win(right)
end)

test("with winbuf.nvim there is one row of files over the whole review", function()
  package.loaded["winbuf.render"] = {
    tabs = function()
      return { "%#A#%@v:lua.first@ 100%% " .. ("é"):rep(40) .. " %X", "%#B#%@v:lua.second@ !5 Better cart %X" }
    end,
  }
  keys("gg}") -- to the second file
  local want = " 100% " .. ("é"):rep(40) .. "  !5 Better cart "
  local function top_row()
    vim.cmd("redraw!")
    local text = ""
    for col = 1, vim.o.columns do
      text = text .. vim.fn.screenstring(1, col)
    end
    return text
  end
  vim.wait(1000, function() -- the places between the windows are filled a moment later
    return not top_row():find("│", 1, true)
  end, 10)
  local row = top_row()
  eq(vim.fn.strcharpart(row, 0, vim.fn.strcharlen(want)), want)
  eq(row:find("│", 1, true), nil)
  assert(vim.endswith(row, " link  +1 -1 "), row)
  local bar = vim.api.nvim_eval_statusline(vim.wo.winbar, { winid = 0, use_winbar = true })
  assert(bar.str:find("+1 -1", 1, true))

  local on_top
  package.loaded["winbuf.render"].put_on_top = function(_, text)
    on_top = text
    return true
  end
  vim.wait(1000, function() -- its own lines again, the row is above all windows
    return top_row():find("Files · ", 1, true) and top_row():find("│", 1, true)
  end, 10)
  row = vim.api.nvim_eval_statusline(on_top, { maxwidth = 500 }).str
  eq(vim.fn.strcharpart(row, 0, vim.fn.strcharlen(want)), want)
  eq({ row:find("+1 -1", 1, true), top_row():find("5 Better cart", 1, true) }, {})
  assert(top_row():find("+1 -1", 1, true), top_row())
  vim.g.review_fold_tests = true -- not in the row with the files, which may be full
  vim.cmd("redraw!")
  assert(top_row():find(" tests ", 1, true) and not on_top:find(" tests ", 1, true), top_row())
  vim.g.review_fold_tests = nil
  package.loaded["winbuf.render"] = nil
  vim.cmd("redraw!")
end)

test("Enter shows the whole file, and only its changes again", function()
  keys("gg/line ten<CR>")
  local folded = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  keys("<CR>")
  eq(line(), "line ten")
  assert(vim.fn.search("^line 30$", "nw") > 0)
  assert(vim.fn.search("^line 62$", "nw") > 0)
  keys("zg")
  eq(vim.g.review_grey_unfolded, false)
  local new_nvim = vim.system({ vim.v.progpath, "--clean", "--headless", "--cmd", "set rtp^=" .. root,
    "-c", "lua require('better-review') io.stdout:write(tostring(vim.g.review_grey_unfolded))", "-c", "qa!" }):wait()
  eq(new_nvim.stdout, "false") -- remembered
  keys("zg")
  eq(vim.g.review_grey_unfolded, true)
  eq(vim.fn.search("  ⋯ 7 lines hidden", "nw"), 0)
  keys("/line 57$<CR><CR>") -- hidden after folding: the closest visible line is 53
  eq(line(), "line 53")
  eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), folded)
  keys("gg/⋯ 33 lines<CR><CR>")
  assert(vim.fn.search("^line 14$", "nw") > 0, "the part is shown")
  eq(vim.fn.search("^line 62$", "nw"), 0)
  keys("/line ten<CR><CR>") -- the rest too
  assert(vim.fn.search("^line 62$", "nw") > 0)
  keys("<CR>")
  eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), folded)
end)

test("r marks a file as reviewed, folds it and goes on", function()
  local all = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  keys("gg/line ten<CR>r")
  eq(line(), "src/gone.lua [D]") -- the next one
  assert(list_text():find("reviewed: 1 of 9", 1, true), list_text())
  assert(list_text():find("✓ M cart.lua", 1, true), list_text())
  eq(vim.fn.search("line ten", "nw"), 0)
  keys("{")
  eq(line(), "▶ src/cart.lua [M] ✓ · 7 changed lines")
  keys("<CR>") -- looks into it, still reviewed
  assert(vim.fn.search("line ten", "nw") > 0)
  keys("<CR>") -- and closes it again
  eq({ line(), vim.fn.search("line ten", "nw") }, { "▶ src/cart.lua [M] ✓ · 7 changed lines", 0 })
  keys("<CR>/line ten<CR><CR>") -- in the code: the whole file
  eq({ line(), vim.fn.search("^line 30$", "nw") > 0 }, { "line ten", true })
  keys("<CR>{")
  keys("r")
  eq(line(), "src/cart.lua [M]")
  eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), all)
  assert(list_text():find("reviewed: 0 of 9", 1, true), list_text())
  keys("gg/line ten<CR>r")
  local buf = vim.api.nvim_get_current_buf()
  local _, view = debug.getupvalue(vim.fn.maparg("r", "n", false, true).callback, 2)
  assert(view:go_to_line("src/cart.lua", 10, 0, "line ten"), "gd into a folded file opens it")
  eq({ line(), vim.api.nvim_get_current_buf() }, { "line ten", buf })
  keys("r")
  keys("<Tab>/cart.lua<CR>r") -- in the file list: stays there
  eq(vim.trim(line()), "✓ M cart.lua")
  keys("r")
  eq(vim.trim(line()), "▢ M cart.lua")
  keys("<Tab><Tab>")
end)

test("m marks one change, folds it and goes on; all of them mark the file", function()
  local _, view = debug.getupvalue(vim.fn.maparg("r", "n", false, true).callback, 2)
  local cart = vim.iter(view.files):find(function(file) return file.path == "src/cart.lua" end)
  local function has(text)
    return vim.fn.search("\\V" .. text, "nw") > 0
  end
  local function in_list(text)
    assert(list_text():find(text, 1, true), list_text())
  end
  for _, layout in ipairs({ function() end, view.toggle_one_column, view.toggle_one_file }) do
    layout(view)
    view:go_to_file(cart)
    keys("/line ten<CR>m")
    local fifty = view.one_column and "line 50" or "line 50 changed"
    eq(line(), fifty)
    eq(vim.fn.line(".") - vim.fn.line("w0"), math.min(vim.fn.line(".") - 1, math.floor(vim.api.nvim_win_get_height(0) / 3))) -- a third down
    in_list("▢ M cart.lua 1/3")
    assert(has("  ✓ reviewed · 2 changed lines") and not has("line ten"))
    if not view.one_column then
      eq(#vim.api.nvim_buf_get_lines(view.buf.old, 0, -1, false), #vim.api.nvim_buf_get_lines(view.buf.new, 0, -1, false))
    end
    keys("gg/✓ reviewed<CR>k)")
    eq(line(), fifty) -- like the changes in a file that is closed
    keys("gg/✓ reviewed<CR><CR>")
    eq({ has("line ten"), view:progress(cart) }, { true, "1/3" }) -- only looks
    view.opened = {}
    view:render()
    assert(view:go_to_line("src/cart.lua", 10, 0, "line ten") and line() == "line ten") -- gd
    keys("m") -- not reviewed anymore
    eq({ line(), view:progress(cart) }, { "line ten" })

    keys("m/added too<CR>mm")
    in_list("✓ M cart.lua")
    in_list("reviewed: 1 of 9")
    eq({ view:row().file.path, view:row().change }, { "src/gone.lua", true }) -- the next change is in another file
    view:go_to_file(cart)
    assert(vim.startswith(line(), "▶ src/cart.lua [M] ✓"), line())
    keys("<CR>")
    assert(has("line ten") and has("added too"))
    keys("/line ten<CR>m") -- in a reviewed file: the others stay
    in_list("▢ M cart.lua 2/3")
    assert(has("line ten") and not has("added too"))
    keys("r")
    in_list("✓ M cart.lua")
    view:go_to_file(cart)
    keys("r") -- takes away all of them
    assert(has("line ten") and has("added too") and not has("✓ reviewed"))
    layout(view)
  end
  view:go_to_file(cart)
  keys("/line ten<CR>m")
  view:go_to_file(cart)
  keys("m") -- on no change: only goes to the next one that is not reviewed
  eq({ line(), view:progress(cart) }, { "line 50 changed", "1/3" })
  keys("gg/✓ reviewed<CR>m") -- not reviewed anymore
  eq(view:progress(cart), nil)
  keys("<Tab>")
  messages = {}
  keys("m") -- in the file list
  assert(said("There is no change here"))
  keys("<Tab><Tab>")
end)

test("the halves get back to the same line when nvim has moved only one", function()
  local _, view = debug.getupvalue(vim.fn.maparg("r", "n", false, true).callback, 2)
  local function top(side)
    return vim.fn.getwininfo(view.win[side])[1].topline
  end
  view:go(20, 10)
  for _, side in ipairs({ "old", "new" }) do
    vim.api.nvim_set_current_win(view.win[side])
    local other = side == "old" and "new" or "old"
    local at = top(side)
    vim.wo[view.win[other]][0].scrollbind = false
    vim.api.nvim_win_call(view.win[other], function() vim.fn.winrestview({ topline = at + 4, lnum = at + 8 }) end)
    vim.wo[view.win[other]][0].scrollbind = true
    eq(top(other), at + 4)
    vim.api.nvim_exec_autocmds("WinScrolled", {})
    eq({ top(side), top(other) }, { at, at })
  end
end)

test("a change with a comment: an open one keeps it open, a resolved one is counted and found", function()
  local _, view = debug.getupvalue(vim.fn.maparg("r", "n", false, true).callback, 2)
  local cart = vim.iter(view.files):find(function(file) return file.path == "src/cart.lua" end)
  local function thread(resolved)
    view:set_threads({ { id = "t", path = "src/cart.lua", side = "new", line = 51, resolved = resolved, notes = { { author = "Ann", at = "", body = "why?" } } } })
  end
  local function has(text)
    return vim.fn.search("\\V" .. text, "nw") > 0
  end
  thread(false)
  keys("gg/line 50 changed<CR>m")
  assert(has("added after 50") and has("why?") and list_text():find("cart.lua 1/3 (1)", 1, true), list_text())
  thread(true)
  assert(not has("added after 50") and has("✓ reviewed · 4 changed lines · 1 comment"))
  keys("gg]n")
  assert(line():find("Ann", 1, true), line())
  for _, go in ipairs({ function() keys("G[n") end, function() view:go_to_thread("t") end }) do
    view.opened = {}
    view:render()
    eq(has("Ann"), false)
    go()
    assert(line():find("Ann", 1, true), line())
  end
  keys("mgg") -- on the comment: the change around it
  eq(view:progress(cart), nil)
  view:set_threads({})
end)

test("a picker of snacks.nvim opens files in place of the code, not of the sidebar", function()
  eq(vim.b[vim.fn.bufnr("review://new/")].snacks_main, true)
end)

test("generated files are known by name or by what they say at the top", function()
  local function generated(path, new, old)
    return diff.is_generated({ path = path, new_lines = new or {}, old_lines = old or {} })
  end
  eq({ generated("a/Cargo.lock"), generated("package-lock.json"), generated("go.sum") }, { true, true, true })
  eq({ generated("a.rs", { "/* automatically generated by rust-bindgen 0.69 */" }), generated("a.go", {}, { "// x DO NOT EDIT." }) }, { true, true })
  eq({ generated("src/lock.rs", { "mod a;" }), generated("clock.lua") }, { false, false })
  local late = vim.split(("x\n"):rep(10) .. "@generated", "\n")
  eq(generated("a.rs", late), false)
end)

test("zf closes files, and nothing in them is lost", function()
  local view = require("better-review.view").open("test", {})
  local function file(path)
    return { path = path, old_path = path, status = "A", added = 3, removed = 0, old_lines = {}, new_lines = { "a", "b", "c" },
      hunks = { { old = 1, old_n = 0, new = 1, new_n = 3 } }, changes = { { old = 1, old_n = 0, new = 1, new_n = 3 } } }
  end
  local function thread(id, path, at)
    return { id = id, path = path, side = "new", line = at, notes = { { author = id, at = "", body = "text" } } }
  end
  view.folded["2.lua"] = true
  view:show({ file("1.lua"), file("2.lua"), file("3.lua") })
  view:set_threads({ thread("t1", "2.lua", 1), thread("t2", "2.lua", 3) })
  local closed = "▶ 2.lua [A] · 3 changed lines · 2 comments"
  assert(vim.fn.search("^b$") > 0)
  view:toggle_fold() -- from inside of it
  eq(line(), "▶ 1.lua [A] · 3 changed lines")
  view:jump("change", 1) -- not into closed files
  eq({ view.current.path, line() }, { "3.lua", "a" })
  assert(vim.fn.search("\\V" .. closed, "w") > 0)

  local function thread_at_cursor()
    return view:row().thread and view:row().thread.id
  end
  view:jump("comment", 1) -- opens it, also from its own line
  eq(thread_at_cursor(), "t1")
  view:toggle_fold()
  eq({ line(), #vim.tbl_filter(function(row) return row.closed end, view.rows) }, { closed, 2 })
  view:jump("file", 1)
  view:jump("comment", -1)
  eq(thread_at_cursor(), "t2")
  view:toggle_fold()
  eq(line(), closed)
  view:toggle() -- Enter opens too
  eq(line(), "2.lua [A]")
  view:close()
  open("5") -- it was behind this one
end)

test("the description: a little markdown, wrapped", function()
  local description = require("better-review.description")
  local function brief(text, width)
    return vim.tbl_map(function(row)
      return row.text:sub(2)
    end, description.rows(text, width or 80))
  end
  eq({ description.rows(nil, 80), description.rows(" \r\n<!-- fill\nthis in -->\n", 80) }, { {}, {} })
  eq(brief("# Why\nIt was slow,\nnow it is not.\n\n\n- one\n  more\n  * [x] done\n  * [ ] open\n2. two\n> said\n---\n| a | b |\n```lua\nlocal  x = 1\n```"), {
    "Why", "It was slow, now it is not.", "", "• one more", "  ☑ done", "  ☐ open", "2. two", "▏ said", ("─"):rep(20), "| a | b |", "  local  x = 1",
  })
  eq(brief("- aaaa bbbb cccc", 12), { "• aaaa bbbb", "  cccc" })

  local function marked(text, width)
    local out = {}
    for _, row in ipairs(description.rows(text, width or 80)) do
      for _, mark in ipairs(row.marks) do
        table.insert(out, { row.text:sub(mark.from + 1, mark.to), mark.group:sub(7), mark.url })
      end
    end
    return out
  end
  eq(marked("a **b `c*d` e** [f `g`](http://x) ![h](/i.png) see http://y/z."), {
    { "c*d", "Code" }, { "b c*d e", "Header" }, { "g", "Code" }, { "f g", "Link", "http://x" },
    { "picture: h", "Link", "/i.png" }, { "http://y/z", "Link", "http://y/z" },
  })
  eq(marked("aaaa **bbbb cccccccccccc** d", 10), { { "bbbb", "Header" }, { "cccccccccc", "Header" }, { "cc", "Header" } }) -- over several rows
  eq(marked("2 * 3 ** 4, `open [x] _y_"), {})
end)

test("the description is in a floating window", function()
  keys("q")
  open("5")
  local json = vim.json.decode(mr_json(head))
  json.description = "About **carts**, see [the plan](/uploads/plan.md)\n\n" .. ("- point\n"):rep(20)
  write(temp .. "/mr.json", vim.json.encode(json))
  vim.cmd("Review 5")
  local _, view = debug.getupvalue(vim.fn.maparg("r", "n", false, true).callback, 2)
  wait("description", function()
    return view.description ~= nil and view.description ~= ""
  end)
  keys("ggD")
  eq({ vim.api.nvim_win_get_config(0).relative, line(), vim.fn.line("$") }, { "editor", " About carts, see the plan", 22 })
  local link = vim.iter(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })):find(function(mark)
    return mark[4].url
  end)
  eq(link[4].url, "https://gitlab.example.com/acme/web/shop/uploads/plan.md")
  keys("D")
  eq(vim.api.nvim_win_get_config(0).relative, "")
  keys("gcD") -- also from the commits
  eq(vim.api.nvim_win_get_config(0).relative, "editor")
  keys("q<Esc>")
  write(temp .. "/mr.json", mr_json(head))
  vim.cmd("Review 5")
  wait("no description", function()
    return (view.description or "") == ""
  end)
  messages = {}
  keys("D")
  assert(said("no description"))
  keys("zc") -- the box was opened
  eq(vim.g.review_hide_commits, true)
end)

test("zo shows one file, and every jump goes on in the others", function()
  local view = require("better-review.view").open("test", { { "n", "<C-o>", function(v) v:go_back() end, "" } })
  local function file(path)
    return { path = path, old_path = path, status = "A", added = 3, removed = 0, old_lines = {}, new_lines = { "a", "b", "c", "d" },
      hunks = { { old = 1, old_n = 0, new = 1, new_n = 3 } }, changes = { { old = 1, old_n = 0, new = 1, new_n = 3 } } }
  end
  local function thread(id, path, at)
    return { id = id, path = path, side = at and "new", line = at, notes = { { author = id, at = "", body = "text" } } }
  end
  local function at()
    local paths = {}
    for _, row in ipairs(view.rows) do
      paths[row.file and row.file.path or "top"] = true
    end
    paths = vim.tbl_keys(paths)
    table.sort(paths)
    return { table.concat(paths, " "), line() }
  end
  view.folded["2.lua"] = true
  view:show({ file("1.lua"), file("2.lua"), file("3.lua") })
  view:set_threads({ thread("whole"), thread("t2", "2.lua", 2), thread("t3", "3.lua", 3) })
  vim.fn.search("3.lua")
  vim.fn.search("^b$")
  view:toggle_one_file()
  eq(at(), { "3.lua", "b" })
  assert(view:badges():find("file 3 of 3", 1, true))
  assert(#view.items >= 3)
  view:toggle_one_file()
  eq(at(), { "1.lua 2.lua 3.lua top", "b" })
  view:toggle_one_file()

  view:jump("file", -1)
  view:jump("file", -1) -- a closed one stays closed
  eq(at(), { "2.lua", "▶ 2.lua [A] · 3 changed lines · 1 comment" })
  view:jump("change", -1)
  eq(at(), { "1.lua top", "a" }) -- comments on everything are above the first file
  view:jump("change", 1) -- not into the closed one
  eq(at(), { "3.lua", "a" })
  view:jump("change", 1) -- no more
  eq(at(), { "3.lua", "a" })
  keys("<C-o>")
  eq(at(), { "1.lua top", "a" })
  keys("<C-o>")
  eq(at()[1], "2.lua")
  view:jump("comment", 1) -- opens it
  eq({ at()[1], view:row().thread.id }, { "2.lua", "t2" })
  view:jump("comment", 1)
  eq({ at()[1], view:row().thread.id }, { "3.lua", "t3" })
  view:jump("comment", -1)
  view:jump("comment", -1)
  eq({ at()[1], view:row().thread.id }, { "1.lua top", "whole" })

  assert(view:go_to_line("3.lua", 4, 0, "d")) -- as gd does
  eq(at(), { "3.lua", "d" })
  keys("gg<C-o>") -- vim's own jump in this file comes first
  eq(at(), { "3.lua", "d" })
  keys("<C-o>")
  eq(at()[1], "1.lua top")

  view:jump("file", 1)
  view:jump("file", 1)
  view:jump("file", 1) -- its first row, which is not the top of the review
  local place = view:place()
  eq(place.path, "3.lua")
  view:go_to_place({})
  eq(at()[1], "1.lua top")
  view:go_to_place(place)
  eq(at(), { "3.lua", "3.lua [A]" })
  view:go_to_place({ path = "3.lua", side = "new", line = 4, text = "d" }) -- a hidden line
  eq(at(), { "3.lua", "d" })
  view:go_to_place({})

  view.files[1].reviewed = true -- as r does
  view:marked({ view.files[1] })
  eq(at(), { "2.lua", "2.lua [A]" })
  view:show({ view.files[1], view.files[3] }) -- other commits, without this file
  eq(at()[1], "1.lua top")
  view:close()
  open("5") -- it was behind this one
end)

test("reviewed files can be hidden, and nothing gets stuck on them", function()
  local view = require("better-review.view").open("test", { { "n", "<C-o>", function(v) v:go_back() end, "" } })
  local function file(path)
    return { path = path, old_path = path, status = "A", added = 1, removed = 0, old_lines = {}, new_lines = { "in " .. path },
      hunks = { { old = 1, old_n = 0, new = 1, new_n = 1 } }, changes = { { old = 1, old_n = 0, new = 1, new_n = 1 } } }
  end
  local list = { file("1.lua"), file("2.lua"), file("3.lua"), file("4.lua") }
  local function shown()
    local paths = {}
    for _, item in pairs(view.items) do
      paths[#paths + 1] = item.file.path:sub(1, 1)
    end
    table.sort(paths)
    return table.concat(paths)
  end
  local function mark(f, on)
    f.reviewed, view.revealed[f.path] = on, nil
    view:render_files()
    view:marked({ f })
  end
  view.info = { { "", "ReviewMuted", counts = true } }
  view:show(list)
  mark(list[2], true)
  eq({ line(), shown() }, { "3.lua [A]", "1234" })
  view:jump("to_review", -1) -- not to 2
  eq(line(), "1.lua [A]")
  view:jump("file", 1)
  view:toggle_hide_reviewed() -- the cursor was on it
  eq({ line(), shown() }, { "3.lua [A]", "134" })
  eq(vim.api.nvim_buf_get_lines(view.buf.files, 0, 1, false), { " reviewed: 1 of 4, 1 hidden" })
  view:jump("file", 1)
  mark(list[4], true) -- the last one: goes on with the first
  eq({ line(), shown() }, { "1.lua [A]", "13" })

  view:set_threads({ { id = "t", path = "2.lua", side = "new", line = 1, notes = { { author = "me", at = "", body = "text" } } } })
  eq({ line(), shown() }, { "1.lua [A]", "123" }) -- there is something to do in it
  view:set_threads({})
  eq(shown(), "13")
  assert(view:go_to_line("2.lua", 1, 0, "in 2.lua")) -- as gd does
  eq({ line(), shown() }, { "in 2.lua", "123" })
  mark(list[2], true)
  eq({ line(), shown() }, { "3.lua [A]", "13" })

  view:go_to_first_unreviewed()
  eq(line(), "1.lua [A]")
  view:jump("file", 1)

  view:toggle_one_file()
  assert(view:badges():find("file 2 of 2", 1, true), view:badges())
  view:go_to_first_unreviewed() -- it is not on the screen
  eq({ line(), view:only_file().path }, { "1.lua [A]", "1.lua" })
  keys("<C-o>")
  eq(line(), "3.lua [A]")
  view:jump("file", -1)
  mark(list[1], true)
  eq({ line(), shown(), view:only_file().path }, { "3.lua [A]", "3", "3.lua" })
  keys("<C-o>") -- back to where it was before 1.lua
  eq(line(), "3.lua [A]")

  vim.api.nvim_set_current_win(view.win.files)
  vim.api.nvim_win_set_cursor(0, { vim.api.nvim_buf_line_count(0), 0 })
  mark(list[3], true) -- in the file list, and it was the last one
  eq(shown(), "")
  vim.api.nvim_set_current_win(view.win.new)
  assert(line():find("All files are reviewed and hidden", 1, true), line())
  view:jump("file", 1)
  eq(view:place(), nil)
  view:go_to_place({ path = "3.lua" })
  view:toggle_one_file()
  view:toggle_one_column()
  view:toggle_hide_reviewed()
  eq(shown(), "1234")
  view:close()
  open("5") -- it was behind this one
end)

test("generated files start closed, one opened by hand stays open", function()
  local is_generated = diff.is_generated
  diff.is_generated = function(file)
    return file.path == "src/added.lua"
  end
  keys("q")
  open("5")
  local _, view = debug.getupvalue(vim.fn.maparg("r", "n", false, true).callback, 2)
  local function closed()
    return vim.iter(view.rows):filter(function(row) return row.closed end):map(function(row) return row.file.path end):totable()
  end
  eq(closed(), { "src/added.lua" })
  assert(vim.fn.search("added.lua", "w") > 0)
  keys("zf")
  eq(closed(), {})
  local before = view.files
  view.review:load() -- as for new commits
  wait("loaded again", function()
    return view.files ~= before
  end)
  eq(closed(), {})
  diff.is_generated = is_generated
end)

test("files where only comments changed", function()
  local function only(old, new, path, status)
    path = path or "a.lua"
    return require("better-review.only_comments").check({ path = path, old_path = path, status = status or "M", old_lines = diff.lines(old), new_lines = diff.lines(new) })
  end
  eq(only("-- one\nlocal a = 1\n", "-- two\n-- more\n\nlocal a = 1 -- why\n"), true)
  eq(only("/* one\n   two */\nint a;\n", "int a; // three\n", "a.c"), true)
  eq(only("-- one\nlocal a = 1\n", "-- two\nlocal a = 2\n"), false)
  eq(only("local a = 1\n", "-- local a = 1\n"), false) -- code that was commented out
  eq(only("int a;\nint b;\n", "/*\nint a;\n*/\nint b;\n", "a.c"), false) -- the line itself is not in the diff
  eq(only('local a = "-- one"\n', 'local a = "-- two"\n'), false)
  eq(only("local a = [[\nx\n]]\n", "-- one\nlocal a = [[\n\nx\n]]\n"), false) -- an empty line in a string
  eq(only("if a then\n  b()\nend\n", "if a then\nb() -- one\nend\n"), false)
  eq(only("---@diagnostic disable\nlocal a = 1\n", "local a = 1\n"), false)
  eq(only("// SAFETY: one\n// two\nint a;\n", "// SAFETY: one\n// three\nint a;\n", "a.c"), false) -- also its second line
  eq(only("-- one\nlocal a = = 1\n", "-- two\nlocal a = = 1\n"), false) -- not understood
  eq({ only("-- one\n", "-- two\n", "a.unknown"), only("", "-- one\n", nil, "A") }, { false, false })
end)

test("files that were only moved are marked, until the user takes it away", function()
  local marks, id = require("better-review.marks"), "host/x/moved!1"
  local function load(on, new_sha)
    vim.g.review_skip_moved_files = on
    local file = { path = "b.lua", old_path = "a.lua", status = "R", old_sha = "1", new_sha = new_sha or "1", old_lines = {}, new_lines = {} }
    marks.load(id, { file })
    return file, rows.text({ kind = "header", file = file, closed = true, changed = 0 }, "new")
  end
  local file, text = load(nil)
  eq({ file.reviewed, text }, { false, "▶ b.lua [R] · 0 changed lines" })
  file, text = load(true)
  eq({ file.reviewed, text }, { true, "▶ b.lua [R] from a.lua ✓ only moved" })
  eq(load(true, "2").reviewed, false) -- also one changed line is read
  marks.set(id, file, false)
  eq(load(true).reviewed, false)
  vim.g.review_skip_moved_files = nil
end)

test("which files are tests", function()
  local is_file = require("better-review.tests").is_file
  for _, path in ipairs({ "tests/a.rs", "x/test/a.lua", "a/cart_test.go", "test_cart.py", "a/cart.test.ts", "cart.spec.js", "cart_spec.rb", "src/tests.rs" }) do
    assert(is_file(path), path)
  end
  for _, path in ipairs({ "src/latest/a.rs", "contest.rs", "src/test_util.rs", "attest.py", "a/testing.lua" }) do
    assert(not is_file(path), path)
  end
end)

test("files where only comments changed are marked, until the user takes it away", function()
  local marks, id = require("better-review.marks"), "host/x/only-comments!1"
  local function load(on, new_sha)
    vim.g.review_hide_comments = on
    local file = { path = "a.lua", old_path = "a.lua", status = "M", old_sha = "1", new_sha = new_sha or "2", old_lines = { "-- one" }, new_lines = { "-- two" } }
    marks.load(id, { file })
    return file
  end
  eq(load(nil).reviewed, false)
  local file = load(true)
  eq({ file.reviewed, rows.text({ kind = "header", file = file }, "new") }, { true, "a.lua [M] ✓ only comments" })
  eq(load(nil).reviewed, false) -- nothing was saved
  marks.set(id, file, false)
  eq({ load(true).reviewed, load(true, "3").reviewed }, { false, true }) -- that version only
  marks.set(id, load(true), true)
  eq({ load(true).reviewed, load(nil).reviewed }, { true, true })
  vim.g.review_hide_comments = nil
end)

test("shows GitLab's comments below their lines", function()
  local function note(body, position, extra)
    return vim.tbl_extend("force", { author = { name = "Ann" }, created_at = "2020-01-01T00:00:00.000Z", body = body,
      system = false, position = position }, extra or {})
  end
  local function at(path, old, new, from, sha)
    return { new_path = path, old_path = path, old_line = old, new_line = new, base_sha = base, head_sha = sha or head,
      line_range = from and { start = { new_line = from } } }
  end
  local plain = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  write(temp .. "/discussions.json", vim.json.encode({
    { id = "1", notes = { note("on a new line\n\n" .. ("word "):rep(60), at("src/cart.lua", nil, 10)), note("a reply") } },
    { id = "2", notes = { note("on a removed line", at("src/cart.lua", 90)) } },
    { id = "3", notes = { note("on a hidden line", at("src/cart.lua", 30, 30, 28)) } },
    { id = "4", notes = { note("done", at("src/cart.lua", nil, 51), { resolved = true }) } },
    { id = "5", notes = { note("older", at("src/cart.lua", nil, 10, nil, "abc")) } },
    { id = "6", notes = { note("about everything") } },
    { id = "8", notes = { note("left half", { new_path = "src/cart.lua", old_path = "src/cart.lua", old_line = 12, new_line = 12, head_sha = head,
      line_range = { start = { type = "old", old_line = 12, new_line = 12 }, ["end"] = { type = "old", old_line = 12, new_line = 12 } } }) } },
    { id = "7", notes = { note("added 1 commit", nil, { system = true }) } },
  }))
  open("5")
  wait("comments", function()
    return vim.fn.search("on a new line", "nw") > 0
  end)
  local new = vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false)
  local function after(text) -- the code line above a comment's heading
    for i, l in ipairs(new) do
      if l:find(text, 1, true) then
        return new[i - 2]
      end
    end
  end
  eq(after("on a new line"), "line ten")
  eq(after("on a hidden line"), "line 30")
  eq(after("│ older"), "src/cart.lua [M]")
  assert(vim.startswith(new[2], "│ about everything"), new[2])
  assert(vim.startswith(new[1], "╭─ Ann · ") and vim.startswith(new[3], "╰──"), new[1])
  assert(vim.iter(new):any(function(l) return vim.startswith(l, "├─ ↳ Ann · ") end))
  assert(vim.iter(new):any(function(l) return l:find("lines 28-30", 1, true) end))
  assert(vim.tbl_contains(new, "✓ Ann: done"))
  assert(not vim.iter(new):any(function(l) return l:find("added 1 commit", 1, true) or l:find("on a removed", 1, true) end))
  local old = vim.api.nvim_buf_get_lines(vim.fn.bufnr("review://old/"), 0, -1, false)
  eq(#old, #new)
  for i, l in ipairs(old) do
    if vim.startswith(l, "│ on a removed line") then
      eq(old[i - 2], "line 90")
    end
  end
  local function in_box(lines, text)
    return vim.iter(lines):any(function(l) return vim.startswith(l, "│ " .. text .. " ") end)
  end
  assert(in_box(old, "on a removed line"))
  assert(in_box(old, "left half") and not in_box(new, "left half"))
  assert(list_text():find("cart.lua (5)", 1, true), list_text())
  keys("gg/done<CR><CR>")
  assert(line():find("resolved", 1, true), line())
  keys("<CR>")
  eq(line(), "✓ Ann: done")
  keys("gg/line ten<CR>)")
  eq(line(), "line 50 changed")
  keys(")") -- a comment in the middle of a change does not split it
  eq(line(), "") -- the removed line 90
  write(temp .. "/discussions.json", "[]")
  open("5")
  wait("no comments", function()
    return vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), plain)
  end)
  keys("gg")
end)

local function posts()
  local out = {}
  for _, l in ipairs(vim.fn.filereadable(temp .. "/posts.log") == 1 and vim.fn.readfile(temp .. "/posts.log") or {}) do
    out[#out + 1] = vim.json.decode(l)
  end
  return out
end

test("comments are written, changed and sent", function()
  write(temp .. "/discussions.json", vim.json.encode({ { id = "t1", notes = { {
    author = { name = "Ann" }, created_at = "2020-01-01T00:00:00Z", body = "why?", system = false, resolved = false,
    position = { new_path = "src/cart.lua", old_path = "src/cart.lua", new_line = 10, head_sha = head },
  } } } }))
  open("5")
  local view = vim.api.nvim_get_current_win()
  local function shown(text)
    return vim.iter(vim.api.nvim_buf_get_lines(0, 0, -1, false)):any(function(l)
      return l:find(text, 1, true) ~= nil
    end)
  end
  wait("comments", function()
    return shown("why?")
  end)
  local function type_comment(where, text)
    keys(where .. "c")
    eq(vim.bo.filetype, "markdown")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split(text, "\n"))
    keys("<CR>")
    eq(vim.api.nvim_get_current_win(), view)
  end
  keys("R")
  type_comment("gg/^line 50 changed<CR>Vj", "two lines")
  assert(shown("lines 50-51"))
  type_comment("gg/^line 12$<CR>", "unchanged line")
  type_comment("gg/why<CR>", "because")
  type_comment("gg/unchanged line<CR>", "changed text")
  assert(shown("changed text") and not shown("unchanged line"))
  keys("gg/^line 12$<CR>c")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "never mind" })
  keys("i<Esc>")
  eq(vim.api.nvim_get_current_win(), view)
  assert(not shown("never mind"))
  type_comment("gg/^line 12$<CR>", "oops")
  keys("gg]n]n")
  assert(line():find("You, not sent", 1, true), line())
  keys("[n")
  assert(line():find("Ann", 1, true), line())
  keys("d") -- not mine
  assert(shown("why?"))
  local confirm, answer = vim.fn.confirm, 2
  vim.fn.confirm = function()
    return answer
  end
  keys("/oops<CR>d")
  assert(shown("oops"))
  answer = 1
  keys("d")
  vim.fn.confirm = confirm
  assert(not shown("oops"))

  open("5") -- still there after GitLab was asked again
  assert(shown("because") and shown("two lines"))
  eq(posts(), {}) -- nothing was sent so far

  local choices
  local select = vim.ui.select
  vim.ui.select = function(items, _, cb)
    choices = #items
    cb(vim.iter(items):find(function(item)
      return item[1] == "Post them to GitLab" or #items == 6 and vim.startswith(item[1], "Approve")
    end))
  end
  keys("S")
  eq(choices, 10)
  wait("sent", function()
    return said("Sent 3 comments")
  end)
  local sent = posts()
  eq(#sent, 3)
  local hash = require("better-review.sha1")("src/cart.lua")
  eq(sent[1], { body = "two lines", position = {
    position_type = "text", base_sha = base, start_sha = base, head_sha = head, old_path = "src/cart.lua", new_path = "src/cart.lua",
    new_line = 51, line_range = {
      start = { line_code = hash .. "_51_50", type = "new", new_line = 50 },
      ["end"] = { line_code = hash .. "_51_51", type = "new", new_line = 51 },
    },
  } })
  eq({ sent[2].position.old_line, sent[2].position.new_line, sent[2].position.line_range }, { 12, 12 })
  eq(sent[3], { body = "because" })
  local confirm, asked = vim.fn.confirm, nil
  vim.fn.confirm = function(question) asked = question return 1 end
  keys("S") -- nothing about comments is left
  vim.fn.confirm = confirm
  eq(choices, 6)
  assert(asked:find("You have not reviewed all of it", 1, true), asked)
  wait("approved", function()
    return said("Approved !5")
  end)
  eq(posts()[4], { sha = head })
  vim.ui.select = select
  write(temp .. "/discussions.json", "[]")
  open("5")
  wait("no comments", function()
    return not shown("why?")
  end)
  keys("gg")
end)

test("comments on a whole file and on the whole merge request", function()
  open("5")
  local function has(text) return vim.fn.search("\\V" .. text, "nw") > 0 end
  local function type_comment(where, text)
    keys(where)
    eq(vim.bo.filetype, "markdown")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
    keys("<CR>")
  end
  local before = #posts()
  type_comment("gg/^line ten<CR>C", "all of it, at once")
  wait("post", function() return #posts() == before + 1 end)
  eq(posts()[before + 1], { body = "all of it, at once" })

  -- On a comment on everything, no file is marked in the list
  local list_win = vim.fn.bufwinid("review://files/")
  local function marked()
    return #vim.tbl_filter(function(mark)
      return mark[4].line_hl_group == "ReviewCurrent"
    end, vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(list_win), -1, 0, -1, { details = true }))
  end
  keys("gg/^line ten<CR>")
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
  eq({ marked(), vim.api.nvim_win_get_cursor(list_win)[1] > 1 }, { 1, true })
  keys("gg")
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
  eq({ line():find("src/", 1, true), marked(), vim.api.nvim_win_get_cursor(list_win)[1] }, { nil, 0, 1 })

  -- There the top line has the title: a long one is cut at its end, and the badges stay
  local old_json = table.concat(vim.fn.readfile(temp .. "/mr.json"), "\n")
  local json = vim.json.decode(old_json)
  json.title = "Start " .. ("of a long title "):rep(10)
  write(temp .. "/mr.json", vim.json.encode(json))
  write(temp .. "/discussions.json", vim.json.encode({ { id = "t1", notes = {
    { id = 1, author = { name = "Me", id = 7 }, created_at = "2020-01-01T00:00:00Z", body = "all of it, at once", system = false },
  } } }))
  open("5")
  local function bar()
    return vim.api.nvim_eval_statusline(vim.wo.winbar, { winid = 0, use_winbar = true }).str
  end
  wait("title", function() return bar():find("Start", 1, true) or bar():find("long title", 1, true) end)
  keys("ggR")
  assert(bar():find("Start of a", 1, true) and bar():find("…  REVIEW · 0 not sent", 1, true), bar())
  keys("R")
  write(temp .. "/mr.json", old_json)
  write(temp .. "/discussions.json", "[]")
  open("5")
  wait("old title", function() return not bar():find("long title", 1, true) end)
  keys("R")
  type_comment("gg/^src.cart.lua<CR>c", "the file")
  type_comment("gg/^line ten<CR>C", "all of it")
  eq(vim.fn.getline(vim.fn.search("the file", "nw") - 2), "src/cart.lua [M]")
  assert(list_text():find("cart.lua (1)", 1, true), list_text())
  keys("<Tab>/cart.lua<CR>") -- the file list too
  type_comment("c", "from the list")
  keys("<Tab><Tab>")
  open("5") -- they are still there
  assert(has("the file") and has("from the list") and has("all of it"))

  local drafts, id = require("better-review.drafts"), "gitlab.example.com/acme/web/shop!5"
  local text = require("better-review.agents").text(vim.tbl_map(function(d)
    return { id = d.id, draft = d, thread = drafts.merge({}, { d }, {})[1] }
  end, drafts.all(id)), { title = "x", folder = "/x", answer = "", what = "merge request", push = true })
  assert(text:find("src/cart.lua (about the whole file, not one line)", 1, true) and text:find("about the merge request as a whole", 1, true), text)

  local ui_select = vim.ui.select
  vim.ui.select = function(items, _, cb)
    cb(vim.iter(items):find(function(item) return item[1] == "Post them to GitLab" end))
  end
  keys("S")
  vim.ui.select = ui_select
  wait("sent", function() return said("Sent 3 comments") end)
  eq(posts()[before + 2], { body = "the file", position = { position_type = "file", base_sha = base, start_sha = base, head_sha = head,
    old_path = "src/cart.lua", new_path = "src/cart.lua" } })
  eq(posts()[before + 3], { body = "all of it" })
  -- One on a file that is gone, or that newer commits changed
  local on_file = drafts.new({ file = { path = "gone.lua", old_path = "before.lua" } }, { base = "a", start = "b", head = "c" })
  eq(drafts.merge({}, { on_file }, {})[1].outdated, true)
  eq(drafts.position(on_file, {}, { base = "x", start = "y", head = "z" }).head_sha, "c")
  eq(drafts.position(on_file, { { path = "gone.lua" } }, { base = "x", start = "y", head = "z" }).head_sha, "z")

  -- How it comes back
  write(temp .. "/discussions.json", vim.json.encode({ { id = "f1", notes = { { id = 1, author = { name = "Ann" }, created_at = "2020-01-01T00:00:00Z",
    body = "back again", system = false, resolvable = true,
    position = { position_type = "file", new_path = "src/cart.lua", old_path = "src/cart.lua", base_sha = base, head_sha = "older" } } } } }))
  open("5")
  wait("GitLab's", function() return has("back again") end)
  local at = vim.fn.search("back again", "nw")
  eq(vim.fn.getline(at - 2), "src/cart.lua [M]")
  assert(not vim.fn.getline(at - 1):find("older version", 1, true))
  write(temp .. "/discussions.json", "[]")
  open("5")
  wait("no comments", function() return not has("back again") end)
  keys("gg")
end)

test("the list of all comments: open ones first, and going to one", function()
  local comments = require("better-review.comments")
  local function thread(id, more)
    return vim.tbl_extend("force", { id = id, resolvable = true, notes = { { author = "Ann", at = "", body = "a\n b" } } }, more)
  end
  local items = comments.items({
    thread("done", { path = "a", line = 1, side = "new", resolved = true }), thread("b9", { path = "b", line = 9, from = 7, side = "new" }),
    thread("b", { path = "b", notes = { { author = "Ann", at = "", body = "x" }, { author = "Bob", at = "", body = "y" } } }),
    thread("gone", { path = "c", line = 3, side = "new", outdated = true }), thread("all", {}), thread("note", { resolvable = false }),
  }, { { path = "a" }, { path = "b" } }, "everything")
  eq(vim.tbl_map(function(i) return i.thread.id end, items), { "all", "b", "b9", "gone", "note", "done" })
  eq(vim.tbl_map(function(i) return i.where end, items), { "everything", "b", "b:7-9", "c:3 (older)", "everything", "a:1" })
  eq({ items[2].text, items[3].text, items[6].state }, { "x (+1)", "a b", "✓ resolved" })

  local function note(id, body, position, resolved)
    return { id = id, notes = { { id = 1, author = { name = "Ann" }, created_at = "2020-01-01T00:00:00Z", body = body, system = false,
      resolvable = true, resolved = resolved, position = vim.tbl_extend("force", { new_path = "src/cart.lua", old_path = "src/cart.lua",
      base_sha = base, head_sha = head }, position) } } }
  end
  open("5")
  keys("A")
  assert(said("There are no comments"))
  write(temp .. "/discussions.json", vim.json.encode({ note("t1", "hidden one", { old_line = 30, new_line = 30 }, true), note("t2", "on removed", { old_line = 90 }) }))
  open("5")
  wait("comments", function() return vim.fn.search("on removed", "nw") > 0 or list_text():find("cart.lua (1)", 1, true) end)
  local ui_select, texts = vim.ui.select, nil
  local function pick(index)
    vim.ui.select = function(list, opts, cb)
      texts = vim.tbl_map(opts.format_item, list)
      cb(list[index])
    end
    keys("A")
    vim.ui.select = ui_select
  end
  keys("gg/^src.cart.lua<CR>zf") -- closed
  pick(2)
  assert(line():find("Ann", 1, true) and line():find("resolved", 1, true), line())
  assert(vim.startswith(vim.fn.getline(vim.fn.line(".") + 1), "│ hidden one "))
  eq(texts[1], "● open      Ann  src/cart.lua:90  on removed")
  pick(1) -- in the left half
  assert(vim.api.nvim_buf_get_name(0):find("review://old/", 1, true) and line():find("Ann", 1, true), line())
  keys("<Tab><Tab><Tab>")
  while not vim.api.nvim_buf_get_name(0):find("review://new/", 1, true) do keys("<Tab>") end
  write(temp .. "/discussions.json", vim.json.encode({ note("t1", "hidden one", { old_line = 30, new_line = 30 }, true) }))
  open("5")
  wait("only the resolved one", function() return not list_text():find("1 thread", 1, true) end)
  keys("gg/^src.cart.lua<CR>rzr")
  eq(vim.fn.search("^src.cart.lua", "nw"), 0)
  pick(1) -- in a file that is hidden
  assert(vim.startswith(vim.fn.getline(vim.fn.line(".") + 1), "│ hidden one "))
  keys("zrgg/^src.cart.lua<CR>r") -- as it was
  write(temp .. "/discussions.json", "[]")
  open("5")
  wait("no comments", function() return not list_text():find("cart.lua (1)", 1, true) end)
  keys("gg")
end)

test("own comments on GitLab are changed there", function()
  local function note(id, author, body)
    return { id = id, author = { id = author, name = "N" .. author }, created_at = "2020-01-01T00:00:00Z", body = body, system = false,
      position = { new_path = "src/cart.lua", old_path = "src/cart.lua", new_line = 10, head_sha = head } }
  end
  write(temp .. "/discussions.json", vim.json.encode({ { id = "t1", notes = { note(1, 7, "mine\r\nhere"), note(2, 8, "theirs") } } }))
  local before = #posts()
  open("5")
  wait("comments", function()
    return vim.fn.search("theirs", "nw") > 0
  end)
  keys("gg/mine<CR>c")
  eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "mine", "here" })
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "better" })
  keys("<CR>")
  assert(vim.fn.search("better", "nw") > 0) -- on screen before GitLab knows
  wait("change, and what GitLab has then", function()
    return #posts() == before + 1 and vim.fn.search("mine", "nw") > 0
  end)
  eq(posts()[before + 1], { body = "better" })
  keys("gg/mine<CR>c")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "refused" }) -- comes back, the text is not lost
  keys("<CR>")
  wait("the text again", function()
    return vim.bo.filetype == "markdown" and vim.api.nvim_get_current_line() == "refused"
  end)
  assert(said("GitLab did not take the change"))
  keys("<Esc>")
  for _, where in ipairs({ "gg/theirs<CR>c" }) do
    keys(where)
    eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "" })
    keys("<Esc>")
  end
  local confirm, answer, asked = vim.fn.confirm, 2, 0
  vim.fn.confirm = function()
    asked = asked + 1
    return answer
  end
  before = #posts()
  keys("gg/theirs<CR>d")
  eq(asked, 0)
  keys("gg/mine<CR>d")
  vim.wait(200)
  eq({ asked, #posts() }, { 1, before })
  keys("gg/mine<CR><CR>") -- folded: the one that is shown
  assert(vim.fn.getline("."):find("▶ N7: mine here", 1, true), vim.fn.getline("."))
  keys("c")
  eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "mine", "here" })
  keys("<Esc>")
  keys("d")
  eq(asked, 2)
  keys("<CR>gg/mine<CR>")
  answer = 1
  write(temp .. "/discussions.json", "[]")
  keys("d")
  vim.fn.confirm = confirm
  eq(vim.fn.search("mine", "nw"), 0) -- gone at once
  assert(vim.fn.search("theirs", "nw") > 0)
  vim.api.nvim_exec_autocmds("VimLeavePre", { group = "better-review.leave" }) -- waits for GitLab
  eq(#posts(), before + 1)
  wait("no comments", function()
    return vim.fn.search("theirs", "nw") == 0
  end)
  keys("gg")
end)

test("what keeps a merge request from being merged", function()
  local function lines(state, open)
    return vim.tbl_map(function(l) return l[1] end, require("better-review.merge").lines(vim.tbl_extend("keep", state, { state = "opened" }), open or 0))
  end
  eq(lines({ status = "mergeable", pipeline = "manual" }), { "✓ ready" })
  eq(lines({ status = "mergeable" }, 1), { "◆ 1 thread" })
  eq(lines({ status = "draft_status", draft = true, conflicts = true, pipeline = "failed" }, 2), { "◌ draft", "✗ conflicts", "✗ pipeline failed", "◆ 2 threads" })
  eq(lines({ status = "ci_must_pass", pipeline = "failed" }), { "✗ pipeline failed" })
  eq(lines({ status = "ci_must_pass" }), { "● pipeline must pass" })
  eq(lines({ status = "not_approved" }), { "● approval missing" })
  eq(lines({ status = "locked_paths" }), { "● locked paths" })
  eq(lines({ status = "ci_still_running", pipeline = "running", auto = true }), { "↻ auto-merge", "● pipeline running" })
  local missing, project = require("better-review.merge").missing, { host = "gitlab.example.com", path = "a/b" }
  local running = { state = "opened", status = "ci_still_running", pipeline = "running" }
  eq(missing(project, running, 0), { pipeline = true })
  eq(missing(project, vim.tbl_extend("force", running, { draft = true, status = "draft_status" }), 0), { draft = true, pipeline = true })
  eq(missing(project, running, 1), nil) -- an open thread
  local manual = vim.tbl_extend("force", running, { pipeline = "manual" })
  eq(lines(manual), { "● pipeline waits for a manual job" })
  eq(missing(project, manual, 0), { pipeline = "manual" })
  eq(missing({ host = "github.com", path = "a/b" }, { state = "opened", status = "ci_checks", pipeline = "checks_running" }, 0), nil)
  eq(lines({ status = "not_open", state = "merged" }, 3), { "◌ merged" })
  local info = require("better-review.merge").info
  eq(info({ status = "not_open", state = "closed" }, 0), { { " ✗ CLOSED ", "ReviewClosed", bar = true } })
  eq(info({ status = "draft_status", state = "opened", draft = true }, 1), { { "◌ draft", "ReviewYellow" }, { "◆ 1 thread", "ReviewYellow" } })
end)

test("S closes one without merging, with a comment or without", function()
  local ui_select, forge = vim.ui.select, require("better-review.gitlab")
  write(temp .. "/mr.json", mr_json(head))
  local function posts()
    return vim.fn.filereadable(temp .. "/posts.log") == 1 and vim.fn.readfile(temp .. "/posts.log") or {}
  end
  local function box()
    messages = {}
    vim.ui.select = function(items, _, cb)
      cb(vim.iter(items):find(function(item) return item[1] == "Close without merging" end))
    end
    keys("S")
    wait("the box", function() return vim.bo.filetype == "markdown" and vim.api.nvim_win_get_config(0).relative ~= "" end)
  end
  local function type_text(text)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
  end
  local before = #posts()
  local function new()
    return vim.tbl_map(vim.json.decode, vim.list_slice(posts(), before + 1))
  end
  open("5")
  wait("state", function() return list_text():find("READY TO MERGE", 1, true) end)
  box()
  keys("<Esc>")
  vim.wait(100)
  eq({ new(), vim.bo.filetype }, { {}, "review" })

  box()
  type_text("refused")
  keys("<CR>")
  wait("comment failed", function() return said("!5 not closed, the comment was not posted") end)
  wait("the box again", function() return vim.bo.filetype == "markdown" end)
  eq(vim.api.nvim_get_current_line(), "refused")
  eq(#new(), 1) -- only the comment was tried
  before = #posts()
  type_text("Not needed any more")
  local close = forge.close
  forge.close = function(_, _, cb) cb("not allowed") end
  keys("<CR>")
  wait("not closed", function() return said("The comment is posted, but !5 not closed: not allowed") end)
  forge.close = close
  eq(new(), { { body = "Not needed any more" } })
  eq(vim.bo.filetype, "review")

  before = #posts()
  box()
  type_text("Bye")
  keys("<CR>")
  wait("closed", function() return said("Closed !5 without merging") end)
  eq(new(), { { body = "Bye" }, { state_event = "close" } })
  wait("the review too", function() return vim.bo.filetype ~= "review" end)

  before = #posts()
  open("5")
  wait("state again", function() return list_text():find("READY TO MERGE", 1, true) end)
  box()
  keys("<CR>")
  wait("closed without a comment", function() return said("Closed !5 without merging") end)
  eq(new(), { { state_event = "close" } })
  wait("the review too", function() return vim.bo.filetype ~= "review" end)
  vim.ui.select = ui_select
end)

test("S merges from inside of a review, with the same checks as the list", function()
  local ui_select, confirm, choices = vim.ui.select, vim.fn.confirm, nil
  local function answer(fields, state)
    local mr = vim.json.decode(mr_json(head))
    mr.state, mr.detailed_merge_status, mr.draft = state or "opened", (fields.detailedMergeStatus or "MERGEABLE"):lower(), fields.draft
    write(temp .. "/mr.json", vim.json.encode(mr))
    write(temp .. "/list.json", vim.json.encode({ data = { p1 = { mergeRequests = { nodes = state and {} or {
      vim.tbl_extend("force", { iid = "5", title = "Better cart", targetBranch = "main", diffHeadSha = head, detailedMergeStatus = "MERGEABLE" }, fields),
    } } } } }))
  end
  local function merges()
    return #vim.tbl_filter(function(l) return l:find("/merge -X PUT", 1, true) end, vim.fn.readfile(temp .. "/glab.log"))
  end
  local function choose()
    messages = {}
    vim.ui.select = function(items, _, cb)
      choices = vim.tbl_map(function(item) return item[1] end, items)
      cb(vim.iter(items):find(function(item) return item[1]:find("[Mm]erge") end))
    end
    keys("S")
  end
  local before, asked, yes = merges(), nil, 2
  vim.fn.confirm = function(question) asked = question return yes end

  answer({ detailedMergeStatus = "DRAFT_STATUS", draft = true })
  open("5")
  wait("draft", function() return list_text():find("merge: ◌ draft", 1, true) end)
  choose()
  eq(choices, { "Approve (not reviewed yet)", "Mark as ready and merge", "Mark as ready", "Tell an agent to rebase (no conflicts)", "Chapterize", "Close without merging" })
  wait("looked", function() return said("GitLab did not say who can approve it") end)
  answer({ diffHeadSha = "newer" }) -- somebody pushed, and that is not on the screen
  choose()
  wait("newer", function() return said("Not merged, !5 has just changed") end)
  eq(asked, nil)

  answer({ detailedMergeStatus = "DISCUSSIONS_NOT_RESOLVED" }) -- what it was before the last thread was resolved
  vim.cmd("Review 5")
  wait("ready", function() return list_text():find("✓ READY TO MERGE", 1, true) end)
  answer({})
  choose()
  eq(choices, { "Approve (not reviewed yet)", "Merge", "Make it a draft", "Tell an agent to rebase (no conflicts)", "Chapterize", "Close without merging" })
  wait("asked", function() return asked end)
  assert(asked:find("into main", 1, true), asked)
  vim.wait(100)
  eq(merges(), before) -- said no
  yes = 1
  choose()
  wait("merged", function() return said("Merged !5 into main") end)
  eq(merges(), before + 1)
  wait("closed", function() return vim.bo.filetype ~= "review" end)
  local drafts, id = require("better-review.drafts"), "gitlab.example.com/acme/web/shop!5"
  open("5")
  wait("ready again", function() return list_text():find("✓ READY TO MERGE", 1, true) end)
  drafts.save(id, { id = "mine", body = "not posted", path = "src/cart.lua", line = 1, side = "new" })
  choose()
  wait("a comment keeps it open", function() return said("The review stays open: 1 comment is only here") end)
  eq(merges(), before + 2)
  eq(vim.bo.filetype, "review")
  drafts.save(id, { id = "mine" })
  answer({ detailedMergeStatus = "NOT_APPROVED" })
  vim.cmd("Review 5")
  wait("approval missing", function() return list_text():find("merge: ● approval missing", 1, true) end)
  choose()
  eq(choices, { "Approve (not reviewed yet)", "Approve and merge", "Make it a draft", "Tell an agent to rebase (no conflicts)", "Chapterize", "Close without merging" })
  wait("looked", function() return said("GitLab did not say who can approve it") end)
  local waiting = { headPipeline = { status = "RUNNING" }, autoMergeEnabled = true }
  answer(waiting)
  local data = vim.json.decode(io.open(temp .. "/mr.json"):read("*a"))
  data.merge_when_pipeline_succeeds, data.head_pipeline = true, { status = "running" }
  write(temp .. "/mr.json", vim.json.encode(data))
  vim.cmd("Review 5")
  wait("auto-merge", function() return list_text():find("↻ auto-merge", 1, true) end)
  asked = nil
  choose()
  eq(choices, { "Approve (not reviewed yet)", "Cancel auto-merge", "Make it a draft", "Tell an agent to rebase (no conflicts)", "Chapterize", "Close without merging" })
  wait("canceled", function() return said("!5 is not merged by itself any more") end)
  assert(asked:find("Cancel that?", 1, true), asked)
  answer({}, "merged")
  vim.cmd("Review 5")
  wait("it says so", function() return list_text():find("✓ MERGED", 1, true) end)
  choose()
  eq(choices, { "Chapterize" }) -- nothing left to merge or approve
  vim.ui.select, vim.fn.confirm = ui_select, confirm
  write(temp .. "/mr.json", mr_json(head))
  keys("q")
end)

test("x resolves a comment on GitLab and folds it, again opens it", function()
  local function discussion(resolved, resolvable)
    write(temp .. "/discussions.json", vim.json.encode({ { id = "t1", notes = { {
      author = { id = 8, name = "Ann" }, created_at = "2020-01-01T00:00:00Z", body = "why?", system = false, resolved = resolved, resolvable = resolvable,
      position = { new_path = "src/cart.lua", old_path = "src/cart.lua", new_line = 10, head_sha = head },
    } } } }))
  end
  local function has(text)
    return vim.fn.search("\\V" .. text, "nw") > 0
  end
  local glab = io.open(temp .. "/bin/glab"):read("*a")
  discussion(false, true)
  open("5")
  wait("comment", function() return has("│ why? ") end)
  assert(list_text():find("merge: ◆ 1 thread", 1, true), list_text())
  local before = #posts()
  discussion(true, true)
  keys("gg/why<CR>x")
  eq(line(), "✓ Ann: why?") -- at once, and the cursor stays on it
  assert(list_text():find("✓ READY TO MERGE", 1, true), list_text())
  keys("x")
  assert(said("Still telling GitLab"))
  wait("told", function() return #posts() == before + 1 end)
  eq(posts()[before + 1], { resolved = true })
  wait("said so", function() return said("Resolving the comment…") and said("Comment resolved") end)
  keys("q")
  open("5")
  wait("folded on open", function() return has("✓ Ann: why?") end)

  write(temp .. "/bin/glab", (glab:gsub("%*refused%*", "*false*")), true)
  keys("gg/why<CR>x")
  assert(has("│ why? "))
  wait("folded again", function() return said("GitLab did not open the comment") and has("✓ Ann: why?") end)
  write(temp .. "/bin/glab", glab, true)
  discussion(false, true)
  keys("gg/why<CR>x")
  wait("open", function() return #posts() == before + 3 and has("│ why? ") end)
  eq(posts()[before + 3], { resolved = false })

  discussion(false, false)
  keys("q")
  open("5")
  wait("comment", function() return has("│ why? ") end)
  keys("gg/why<CR>x")
  assert(said("cannot resolve"))
  eq(#posts(), before + 3)
  write(temp .. "/discussions.json", "[]")
  open("5")
  wait("no comments", function() return not has("why?") end)
  keys("gg")
end)

test("closing the window of the review brings the file from before back", function()
  for _, part in ipairs({ "new", "old" }) do
    vim.cmd("edit " .. temp .. "/first.txt")
    vim.cmd("edit " .. temp .. "/code.txt")
    vim.cmd("silent! only")
    becomes("code.txt")
    open("5")
    becomes("files old new")
    if part == "old" then
      keys("<C-w>h")
    end
    vim.cmd("quit")
    vim.cmd("redraw")
    becomes("code.txt")
    eq({ vim.wo.winfixwidth, vim.wo.winbar, vim.wo.scrollbind, vim.wo.statuscolumn }, { false, "", false, "" })
    eq(vim.fn.bufnr("review://") , -1)
  end
end)

test("tells how a change on GitLab goes, unless that is off", function()
  local start, info, bad = require("better-review.status").start, vim.log.levels.INFO, vim.log.levels.ERROR
  local boxes = {}
  _G.Snacks = { config = { notifier = { enabled = true } }, notifier = { notify = function(message, level, o)
    table.insert(boxes, { message, level, o.timeout, o.id, o.hl and o.hl.border })
  end } }
  messages = {}
  start("doing")("done")
  local id = boxes[1][4]
  eq(boxes, { { "doing", info, false, id, "ReviewBlue" }, { "done", info, nil, id, "ReviewGreen" } }) -- one box, that goes away when it is done
  start("doing")("failed", bad)
  eq({ boxes[4][1], boxes[4][2], boxes[4][4] == id, boxes[4][5] }, { "failed", bad, false })
  eq(messages, {})
  _G.Snacks, messages = nil, {}
  start("doing")("done")
  eq(messages, { "doing", "done" })
end)

test("a reviewed file with an open thread is not folded", function()
  local function discussion(resolved)
    write(temp .. "/discussions.json", vim.json.encode({ { id = "t1", notes = { {
      author = { id = 8, name = "Ann" }, created_at = "2020-01-01T00:00:00Z", body = "why?", system = false, resolved = resolved, resolvable = true,
      position = { new_path = "src/cart.lua", old_path = "src/cart.lua", new_line = 10, head_sha = head },
    } } } }))
  end
  local function has(text)
    return vim.fn.search("\\V" .. text, "nw") > 0
  end
  discussion(false)
  open("5")
  wait("comment", function() return has("│ why? ") end)
  keys("gg/line ten<CR>r")
  assert(has("│ why? ") and has("line ten"))
  assert(list_text():find("✓ M cart.lua", 1, true), list_text())
  eq(line(), "src/gone.lua [D]") -- still goes on to the next one
  keys("r{{")
  eq({ line(), has("▶ src/gone.lua") }, { "src/cart.lua [M] ✓", true }) -- one without threads folds
  keys("q")
  open("5")
  wait("comment", function() return has("│ why? ") end)
  eq(has("▶ src/gone.lua"), true)

  local _, view = debug.getupvalue(vim.fn.maparg("r", "n", false, true).callback, 2)
  keys("gg/line ten<CR>zf") -- closed by hand: new answers of GitLab do not open it
  view.review:fetch_threads()
  vim.wait(300)
  assert(has("▶ src/cart.lua"))
  keys("q")
  discussion(true)
  vim.cmd("Review 5")
  wait("folded", function() return has("▶ src/cart.lua") and view.closed end)
  vim.wait(300)
  assert(has("▶ src/cart.lua"))
  keys("gg/src.cart.lua<CR>r/src.gone.lua<CR>r")
  write(temp .. "/discussions.json", "[]")
  open("5")
  wait("no comments", function() return not has("why?") end)
  assert(list_text():find("reviewed: 0 of 9", 1, true), list_text())
  keys("gg")
end)

test("without a review, a comment is posted at once; R starts and ends one", function()
  open("5")
  local view = vim.api.nvim_get_current_win()
  local function bar()
    return vim.api.nvim_eval_statusline(vim.wo.winbar, { winid = 0, use_winbar = true }).str
  end
  local function type_comment(text)
    keys("gg/^line 12$<CR>c")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
    keys("<CR>")
  end
  local before = #posts()
  type_comment("")
  type_comment("refused") -- comes back, the text is not lost
  wait("the text again", function()
    return vim.bo.filetype == "markdown" and vim.api.nvim_get_current_line() == "refused"
  end)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "at once" })
  keys("<CR>")
  assert(vim.fn.search("at once", "nw") > 0) -- on screen before GitLab knows
  keys("gg/at once<CR>d")
  assert(said("still on its way"))
  wait("posted", function()
    return #posts() == before + 2 and vim.fn.search("at once", "nw") == 0
  end)
  eq(#posts(), before + 2)
  eq({ posts()[before + 2].body, posts()[before + 2].position.new_line }, { "at once", 12 })
  eq(bar():find("REVIEW", 1, true), nil)

  keys("R")
  assert(bar():find("REVIEW · 0 not sent", 1, true), bar())
  assert(vim.wo.winhighlight:find("WinSeparator:ReviewYellow", 1, true), vim.wo.winhighlight)
  keys("q")
  open("5") -- still in it
  view = vim.api.nvim_get_current_win()
  type_comment("later")
  eq(vim.api.nvim_get_current_win(), view)
  assert(bar():find("REVIEW · 1 not sent", 1, true), bar())
  local select, confirm = vim.ui.select, vim.fn.confirm
  vim.ui.select = function(_, _, cb) -- closed without choosing
    cb(nil)
  end
  keys("R")
  assert(bar():find("REVIEW · 1 not sent", 1, true), bar())
  vim.ui.select = function(items, _, cb)
    cb(items[#items])
  end
  vim.fn.confirm = function()
    return 1
  end
  keys("R")
  vim.ui.select, vim.fn.confirm = select, confirm
  eq(bar():find("REVIEW", 1, true), nil)
  keys("R")
  keys("R") -- nothing written: just ends
  assert(vim.wo.winhighlight:find("WinSeparator:ReviewBorder", 1, true), vim.wo.winhighlight)
  eq(bar():find("REVIEW", 1, true), nil)
  eq(#posts(), before + 2)
  keys("gg")
end)

test("nothing is lost if GitLab refuses", function()
  open("5")
  local function comment(lnum, text)
    keys("gg/^line " .. lnum .. "$<CR>c")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
  end
  local function unsent()
    return vim.tbl_map(function(draft) return draft.body end, require("better-review.drafts").all("gitlab.example.com/acme/web/shop!5"))
  end
  comment(12, "refused 1")
  keys("<CR>")
  comment(13, "still writing") -- when the answer comes: the first one waits for this window
  local before = #posts()
  vim.wait(500)
  eq(vim.api.nvim_get_current_line(), "still writing")
  keys("<Esc>")
  wait("the refused one again", function()
    return vim.bo.filetype == "markdown" and vim.api.nvim_get_current_line() == "refused 1"
  end)
  keys("<CR>")
  vim.api.nvim_exec_autocmds("VimLeavePre", { group = "better-review.leave" }) -- closing nvim: kept for the next time
  eq(unsent(), { "refused 1" })
  open("5")
  comment(13, "refused 2")
  keys("<CR>")
  comment(53, "fine")
  keys("<CR>")
  eq(unsent(), { "refused 1", "refused 2", "fine" })
  local select, confirm = vim.ui.select, vim.fn.confirm
  vim.ui.select = function(items, _, cb) cb(items[3]) end
  keys("S")
  wait("refusal", function()
    return said("Sent 0 of 3 comments")
  end)
  eq(unsent(), { "refused 1", "refused 2", "fine" })
  assert(vim.wo.winhighlight:find("ReviewYellow", 1, true))
  vim.ui.select = function(items, _, cb) cb(items[#items]) end
  vim.fn.confirm = function() return 1 end
  keys("S")
  vim.ui.select, vim.fn.confirm = select, confirm
  eq(unsent(), {})
  keys("gg")
end)

test("one column: removed lines above added ones, unchanged ones once", function()
  local cart = by_path["src/cart.lua"]
  local function comments(path, side, line)
    return side == "old" and line == 50 and { { kind = "comment", side = "old", text = "why?" } } or {}
  end
  local out, list = {}, rows.build({ cart }, {}, nil, comments, true)
  for _, row in ipairs(list) do
    if row.kind == "comment" or row.kind == "line" and row.new ~= 47 and (row.old or 0) < 53 and (row.old or 50) > 47 then
      table.insert(out, { rows.side(row), row.old or 0, row.new or 0, rows.text(row, rows.side(row)) })
    end
  end
  eq(out, {
    { "new", 0, 10, "line ten" },
    { "new", 48, 48, "line 48" },
    { "new", 49, 49, "line 49" },
    { "old", 50, 0, "line 50" },
    { "old", 0, 0, "why?" },
    { "new", 0, 50, "line 50 changed" },
    { "new", 0, 51, "added after 50" },
    { "new", 0, 52, "added too" },
    { "new", 51, 53, "line 51" },
    { "new", 52, 54, "line 52" },
  })
  -- The same row is found in the other layout
  local both = rows.build({ cart }, {})
  for i, row in ipairs(list) do
    if row.kind ~= "comment" then
      local there = both[rows.find(both, row)]
      eq({ there.kind, there.from, row.old and there.old, row.new and there.new }, { row.kind, row.from, row.old, row.new })
      if row.kind ~= "blank" then
        eq(rows.find(list, row), i)
      end
    end
  end
end)

test("zs switches to one column and back, on the same line", function()
  write(temp .. "/discussions.json", "[]")
  open("5")
  becomes("files old new")
  local store = require("better-review.store")
  local function bar()
    return vim.api.nvim_eval_statusline(vim.wo.winbar, { winid = 0, use_winbar = true }).str
  end
  local function numbers()
    vim.cmd("redraw")
    return vim.trim(vim.api.nvim_eval_statusline(vim.wo.statuscolumn, { winid = 0, use_statuscol_lnum = vim.fn.line(".") }).str)
  end
  local files_width = vim.api.nvim_win_get_width(vim.fn.bufwinid("review://files/"))
  keys("gg/^line 50 changed$<CR><Tab><Tab>")
  eq(line(), "line 50")
  keys("zs") -- from the old half: on the removed line
  becomes("files new")
  eq({ line(), numbers() }, { "line 50", "50       ▌" })
  eq(vim.api.nvim_win_get_width(vim.fn.bufwinid("review://files/")), files_width)
  assert(bar():find("src/cart.lua", 1, true) and bar():find("+4 -3", 1, true), bar())
  keys("zs")
  becomes("files old new")
  eq({ line(), vim.api.nvim_buf_get_name(0):match("^review://(%a+)") }, { "line 50", "old" })
  keys("<Tab>zs") -- from the new half: on the added line
  eq({ line(), numbers() }, { "line 50 changed", "50 ▌" })
  keys("j")
  eq({ line(), numbers() }, { "added after 50", "51 ▌" })
  keys("gg/^line 52$<CR>")
  eq(numbers(), "52    54")

  -- Moving
  keys("gg/^line ten$<CR>)")
  eq(line(), "line 50")
  keys("(")
  eq(line(), "line 10")
  keys("}")
  eq(line(), "src/gone.lua [D]")
  local lnum = vim.fn.line(".")
  keys("<Tab><Tab>")
  eq({ line(), vim.fn.line(".") }, { "src/gone.lua [D]", lnum })
  keys("[R")
  eq(line(), "empty.txt [A]")
  keys("gg/^line 10$<CR>")
  messages = {}
  keys("gd")
  assert(said("removed"))

  -- Left and shown again, and a split of it
  vim.cmd("edit " .. temp .. "/code.txt")
  becomes("code.txt")
  open("5")
  becomes("files new")
  eq(line(), "line 10")
  vim.cmd("rightbelow vsplit")
  becomes("files new code.txt")
  vim.cmd("close")
  becomes("files new")

  -- Comments
  local before = #posts()
  local function post(where, text)
    keys(where .. "c")
    eq(vim.bo.filetype, "markdown")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
    keys("<CR>")
    before = before + 1
    wait("posted", function()
      return #posts() == before and vim.fn.search("│ " .. text .. " ", "nw") == 0 -- GitLab's stand-in has none
    end)
    local position = posts()[before].position
    local range = position.line_range
    return { position.old_line or 0, position.new_line or 0, range and { range.start.type, range.start.old_line or 0, range["end"].type or "both", range["end"].new_line or 0 } }
  end
  eq(post("gg/^line 50$<CR>", "removed"), { 50, 0 })
  eq(post("gg/^line 50 changed$<CR>", "added"), { 0, 50 })
  eq(post("gg/^line 49$<CR>", "unchanged"), { 49, 49 })
  eq(post("gg/^line 50$<CR>V2j", "both"), { 0, 51, { "old", 50, "new", 51 } })
  eq(post("gg/^line 50$<CR>V4j", "to unchanged"), { 51, 53, { "old", 50, "both", 53 } })

  -- In a review it waits here, with all its lines in the title and next to the numbers, in both layouts
  keys("R")
  keys("gg/^line 50$<CR>V2jc")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "waits" })
  keys("<CR>")
  assert(vim.fn.search("lines old 50 to new 51", "nw") > 0)
  keys("gg/^line 50$<CR>")
  eq(numbers(), "50      ╭▌")
  keys("/waits<CR>zs")
  assert(line():find("50 to new 51", 1, true) or line():find("waits", 1, true), line())
  keys("gg/^line 50 changed$<CR>")
  eq(numbers(), "50╭▌")
  keys("gg/waits<CR>")
  local confirm = vim.fn.confirm
  vim.fn.confirm = function()
    return 1
  end
  keys("d")
  vim.fn.confirm = confirm
  keys("R")

  -- Remembered, next to the other setting
  keys("zgzszg")
  eq(store.read("settings"), { hide_commits = true, grey_unfolded = true, one_column = true, hide_reviewed = false, hide_drafts = false })
  keys("q")
  open("5")
  becomes("files new")
  keys("zs")
  becomes("files old new")
  eq(vim.g.review_one_column, false)
  keys("gg")
end)

test("spaces are ignored unless the setting says no", function()
  for _, case in ipairs({ { nil, true }, { true, true }, { false, false } }) do
    vim.g.review_ignore_space = case[1]
    local view = require("better-review.view").open("test", {})
    eq(view.ignore_space, case[2])
    view:close()
  end
  vim.g.review_ignore_space = false
end)

test("ignoring spaces: shown like git diff -w, sent like the real diff", function()
  local dir = temp .. "/spaces"
  vim.fn.mkdir(dir)
  sh(dir, "git", "init", "-qb", "main")
  write(dir .. "/a.rs", "fn first() {}\n\nfn run() {\n    one();\n    two();\n    three();\n    four();\n    five();\n}\n" .. numbered(30) .. "tail\n")
  write(dir .. "/b.txt", numbered(12, { [6] = "\tsix" }))
  local from = commit(dir, "base")
  write(dir .. "/a.rs", "fn first() {}\n\nfn run() {\n    if ready {\n        one();\n        two();\n        three();\n    }\n    four();\n    five();\n}\n"
    .. numbered(30, { [20] = { "line 20", "" }, [30] = "line  30" }) .. "tail!\n")
  write(dir .. "/b.txt", numbered(12, { [6] = "  six " }))
  local to, list = commit(dir, "spaces"), nil
  git.diff(dir, from, to, function(err, result)
    assert(not err, err)
    list = result
  end)
  wait("diff", function()
    return list
  end)
  local wanted = diff.parse(vim.system({ "git", "-C", dir, "diff", "-w", "--raw", "-z", "--patch", "--full-index", from, to }):wait().stdout)
  local a, b = list[1], list[2]
  local real = vim.deepcopy(a.changes)
  for _, key in ipairs({ "hunks", "changes", "added", "removed" }) do
    eq(diff.without_space(a)[key], wanted[1][key])
  end
  eq(a.changes, real)

  local marks, id = require("better-review.marks"), "host/x/spaces!1"
  local view = require("better-review.view").open("test", {})
  view:show(list)
  local function shown()
    return vim.iter(view.rows):map(function(row)
      return row.file == a and row.change and (row.new or -row.old) or nil
    end):totable()
  end
  eq(#shown(), 8)
  marks.set(id, a, true)
  vim.fn.search("^        two();")
  view:toggle_space()
  eq(vim.api.nvim_get_current_line(), "        two();")
  eq(shown(), { 4, 8, 32, 43 })
  assert(view:badges():find(" spaces ", 1, true))
  marks.load(id, list)
  eq(a.reviewed, true)

  -- What GitLab gets for a line that looks unchanged: the real one
  local drafts, mr = require("better-review.drafts"), { base = "b", start = "s", head = "h" }
  local function sent(keys_)
    if keys_ then
      vim.cmd("normal! " .. keys_)
    end
    local position = drafts.position(drafts.new(view:commented(), mr), list, mr)
    vim.cmd("normal! \27")
    local range = position.line_range
    return { position.old_line or 0, position.new_line or 0, range and range.start.type, range and range.start.line_code:match("_(.*)") }
  end
  eq(sent(), { 0, 6 })
  eq(sent("Vj"), { 0, 7, "new", "7_6" })
  view:toggle_one_column()
  eq(vim.api.nvim_get_current_line(), "        three();")
  eq(sent("Vk"), { 0, 7, "new", "7_6" })
  view:toggle_one_column()
  vim.api.nvim_set_current_win(view.win.old)
  vim.fn.search("^    two();", "w")
  eq(sent(), { 5, 0 })
  view:toggle_space()
  eq(vim.api.nvim_get_current_line(), "    two();")

  -- Nothing but spaces: says so, keeps its comments, and the cursor comes back out of hidden lines
  vim.api.nvim_set_current_win(view.win.new)
  vim.fn.search("^  six ", "w")
  view:toggle_space()
  eq(view:row().kind, "gap")
  assert(vim.fn.search("Only spaces changed", "nw") > 0)
  view:toggle_space()
  eq(vim.api.nvim_get_current_line(), "  six ")
  view:set_threads({ { id = "t", path = "b.txt", side = "old", line = 6, notes = { { author = "Ann", at = "", body = "tab?" } } } })
  view:toggle_space()
  eq(vim.api.nvim_get_current_line(), "  six ")
  eq(#vim.tbl_filter(function(row) return row.thread end, view.rows) > 0, true)
  view:close()
  open("5") -- it was behind this one
end)

test("a comment on removed and added lines comes back from GitLab as that", function()
  write(temp .. "/discussions.json", vim.json.encode({ { id = "t1", notes = { {
    author = { name = "Ann" }, created_at = "2020-01-01T00:00:00Z", body = "block", system = false, resolved = false,
    position = { new_path = "src/cart.lua", old_path = "src/cart.lua", new_line = 51, head_sha = head,
      line_range = { start = { type = "old", old_line = 50 }, ["end"] = { type = "new", new_line = 51 } } },
  } } } }))
  local thread
  require("better-review.gitlab").threads({ host = "gitlab.example.com", path = "acme/web/shop", root = repo }, 5, head, function(_, list)
    thread = list[1]
  end)
  wait("thread", function()
    return thread
  end)
  eq({ thread.side, thread.line, thread.first }, { "new", 51, { side = "old", line = 50 } })
end)

test("after switching layouts far down, both halves are at the same place", function()
  local child, lua, stop = second_nvim()
  lua([=[
    vim.opt.rtp:prepend(...)
    vim.o.scrolloff = 4
    view = require("better-review.view").open("test", { { "n", "zs", function(v) v:toggle_one_column() end, "" } })
    local file = { path = "a", old_path = "a", status = "M", added = 80, removed = 80, hunks = {}, changes = {}, old_lines = {}, new_lines = {} }
    for i = 1, 400 do
      file.old_lines[i], file.new_lines[i] = "line " .. i, i % 5 == 0 and "new " .. i or "line " .. i
      if i % 5 == 0 then
        table.insert(file.changes, { old = i, old_n = 1, new = i, new_n = 1 })
      end
    end
    file.hunks = { { old = 1, old_n = 400, new = 1, new_n = 400, title = "" } }
    view:show({ file })
    vim.api.nvim_set_current_win(view.win.new)
  ]=], root)
  vim.rpcrequest(child, "nvim_input", "200G")
  local before
  for i = 1, 5 do
    vim.wait(100)
    local now = lua([=[
      local function top(win)
        return win and vim.fn.getwininfo(win)[1].topline
      end
      return { vim.api.nvim_get_current_line(), top(view.win.new), top(view.win.old) or top(view.win.new), vim.fn.winline() }
    ]=])
    eq(now[2], now[3])
    before = before or { now[1], now[4] }
    eq({ now[1], now[4] }, before) -- also as far from the top as before
    vim.rpcrequest(child, "nvim_input", i == 3 and "<C-e><C-y>" or "zs")
  end
  stop()
end)

test("changes show before GitLab's list has them", function()
  local merge = require("better-review.drafts").merge
  local threads = { { id = "t", notes = { { body = "a", edit = "1" }, { body = "b", edit = "2" } } }, { id = "u", notes = { { body = "c", edit = "3" } } } }
  local out = merge(threads, {}, {}, { { edit = "1", body = "A" }, { edit = "3" }, { draft = { id = "n", body = "new", reply_to = "t" }, author = "Me" } })
  eq(#out, 1)
  eq(vim.tbl_map(function(note) return note.body end, out[1].notes), { "A", "b", "new" })
  eq({ out[1].notes[3].author, out[1].notes[3].draft }, { "Me" })
  eq(threads[1].notes[1].body, "a")
end)

test("a comment follows its line to newer commits", function()
  local drafts = require("better-review.drafts")
  local file = by_path["src/cart.lua"]
  local mr = { base = "b", start = "s", head = "h" }
  local draft = drafts.new({ file = file, side = "new", line = 60, from = 58 }, mr)
  eq({ draft.ends[2].old, draft.ends[2].new }, { 58, 60 })
  local newer = vim.tbl_extend("force", file, { new_lines = vim.list_extend({ "x", "y" }, file.new_lines),
    changes = { { old = 1, old_n = 0, new = 1, new_n = 2 } } })
  local now = { base = "b", start = "s", head = "h2" }
  local thread = drafts.merge({}, { draft }, { newer })[1]
  eq({ thread.from, thread.line, thread.outdated }, { 60, 62 })
  local position = drafts.position(draft, { newer }, now)
  eq({ position.head_sha, position.old_line, position.new_line }, { "h2", 60, 62 })
  -- An unchanged line, in the left half
  local left = drafts.position(drafts.new({ file = file, side = "old", line = 12, from = 12 }, mr), { file }, mr)
  eq({ left.old_line, left.new_line, left.line_range["end"].type }, { 12, 12, "old" })
  local gone = vim.tbl_extend("force", file, { new_lines = { "x" } })
  eq(drafts.merge({}, { draft }, { gone })[1].outdated, true)
  position = drafts.position(draft, { gone }, now) -- on the version it was written on
  eq({ position.head_sha, position.old_line, position.new_line }, { "h", 58, 60 })
end)

test("lines in both halves, and GitLab's names for them", function()
  local file = by_path["src/cart.lua"]
  eq(diff.position(file, "new", 10), { old = 11, new = 10, type = "new" })
  eq(diff.position(file, "old", 50), { old = 50, new = 50, type = "old" })
  eq(diff.position(file, "new", 53), { old = 51, new = 53 })
  eq(diff.position(file, "old", 100), { old = 100, new = 101 })
  local sha1 = require("better-review.sha1")
  eq(sha1("abc"), "a9993e364706816aba3e25717850c26c9cd0d89d")
  eq(sha1(""), "da39a3ee5e6b4b0d3255bfef95601890afd80709")
  eq(sha1(("a"):rep(119)), "ee971065aaa017e0632a8ca6c77bb3bf8b1dfc56")
end)

test("the box of a comment is as wide as its text", function()
  local threads = require("better-review.threads")
  local thread = { id = "1", path = "a", line = 3, side = "new", notes = {
    { author = "Ann", at = "", body = "short, but wrapped" }, { author = "Bö", at = "", body = "ok" },
  } }
  local function text(...)
    return vim.tbl_map(function(row)
      return row.text
    end, threads.rows(thread, ...))
  end
  eq(text(16), {
    "╭─ Ann ──────╮",
    "│ short, but │",
    "│ wrapped    │",
    "├─ ↳ Bö ─────┤",
    "│ ok         │",
    "╰────────────╯",
  })
  for _, row in ipairs(threads.rows(thread, 16)) do
    assert(row.filled)
    if row.author then
      assert(vim.tbl_contains({ "Ann", "↳ Bö" }, row.text:sub(row.head + 1, row.from)), row.text)
    end
  end
end)

test("brackets show which lines a comment is about", function()
  local threads = require("better-review.threads")
  local function line(n)
    return { kind = "line", new = n }
  end
  local function comment(id, from, to)
    return { kind = "comment", side = "new", border = id, thread = { id = id, from = from, line = to } }
  end
  local a, b = comment("a", 2, 3), comment("b", 1, 3)
  local rows = { { kind = "header" }, line(1), line(2), line(3), a, a, b, b, line(4), comment("c", 4, 4) }
  local spans = threads.spans(rows, function()
    return false
  end)
  local out = {}
  for i = 1, #rows do
    out[i] = spans[i] and spans[i].new[1] or ""
  end
  eq(out, { "", "╭", "├", "│", "├─", "│", "╰─", "", "", "" })
  eq(threads.spans(rows, function()
    return true
  end), {})
end)

test("marks are saved, for one version of a file", function()
  local marks = require("better-review.marks")
  local a, b = { path = "a", old_sha = "1", new_sha = "2" }, { path = "b", old_sha = "1", new_sha = "2" }
  marks.set("host/x/y!1", a, true)
  marks.set("host/x/y!1", b, true)
  local function loaded(id, new_sha)
    local list = { { path = "a", old_sha = "1", new_sha = new_sha }, { path = "b", old_sha = "1", new_sha = "2" } }
    marks.load(id, list)
    return { list[1].reviewed, list[2].reviewed }
  end
  eq(loaded("host/x/y!1", "2"), { true, true })
  eq(loaded("host/x/y!1", "3"), { false, true })
  eq(loaded("host/x/y!2", "2"), { false, false })
  marks.set("host/x/y!1", b, false)
  eq(loaded("host/x/y!1", "2"), { true, false })
end)

test("marks of single changes: they move along, and the same change twice is two", function()
  local marks, store, id = require("better-review.marks"), require("better-review.store"), "host/x/changes!1"
  local function changes_of(file)
    local changes = diff.name(file, diff.without_space(file).changes)
    return changes, #changes
  end
  local function load(old, new, sha)
    local file = { path = "a", old_path = "a", status = "M", old_sha = "1", new_sha = sha, old_lines = vim.split(old, " "), new_lines = vim.split(new, " ") }
    marks.load(id, { file }, changes_of)
    local on = vim.tbl_map(function(change)
      return file.marked[change.key] == true
    end, diff.name(file, changes_of(file)))
    return file, on
  end
  local function mark(file, i, on)
    marks.set(id, file, false, { [changes_of(file)[i].key] = on })
  end
  local file, on = load("a b c d e f", "a B c d E f", "2")
  eq(on, { false, false })
  mark(file, 1, true)
  file, on = load("a b c d e f", "a B c d E f", "2")
  eq({ on, file.reviewed }, { { true, false }, false })
  file, on = load("a b c d e f", "0 1 a B c d E! f", "3") -- moved down, and something else is another change now
  eq({ on, file.reviewed }, { { false, true, false }, false })
  eq(select(2, load("a b c d e f", "a B2 c d E f", "4")), { false, false })
  file = load("a b c d e f", "a B c d e f", "5")
  eq(file.reviewed, true) -- what was not reviewed is gone
  mark(load("a b c d e f", "a B c d E f", "2"), 1, false)
  eq(select(2, load("a b c d e f", "a B c d E f", "2")), { false, false })

  file = load("a c a c", "a B c a B c", "6")
  mark(file, 2, true)
  eq(select(2, load("a c a c", "a B c a B c", "6")), { false, true })

  -- As they were saved before: one version alone, or a list. They stay, also next to single changes
  store.write(id, nil, { a = "1:7", b = { "1:7" } })
  file = load("a b", "a B", "7")
  eq(file.reviewed, true)
  file = load("a b", "a X", "8")
  marks.set(id, file, true)
  eq(store.read(id), { a = { "1:7", "1:8" }, b = { "1:7" } })
  mark(load("a b", "a X", "8"), 1, true)
  eq(load("a b", "a B", "7").reviewed, true)
end)

test("what is an import", function()
  -- nvim has no parser of its own for a language with imports
  local get_string_parser = vim.treesitter.get_string_parser
  vim.treesitter.get_string_parser = function(text, lang)
    eq({ text, lang }, { "use a::{\n  B,\n};\nB", "rust" })
    local function node(kind, parent)
      return { type = function() return kind end, parent = function() return parent end }
    end
    local import, code = node("identifier", node("use_list", node("use_declaration", node("source_file")))), node("identifier", node("source_file"))
    return { parse = function() return { { root = function()
      return { named_descendant_for_range = function(_, line) return line < 3 and import or code end }
    end } } end }
  end
  write(temp .. "/import.rs", "use a::{\n  B,\n};\nB\n")
  local is_import = require("better-review.lsp").import_finder()
  eq({ is_import(temp .. "/import.rs", 2, 2), is_import(temp .. "/import.rs", 4, 0) }, { true, false })
  vim.treesitter.get_string_parser = get_string_parser
  write(temp .. "/import.nothing", "use a;\n")
  eq({ is_import(temp .. "/import.nothing", 1, 4), is_import(temp .. "/gone.rs", 1, 0) }, { false, false })
end)

test("gd asks about the right place, Ctrl-o comes back", function()
  local asked
  local target = { "/src/helper.lua", 1, 0 }
  local empty_answers = 2 -- like a server that is still loading
  local uses, asked_uses = {}
  vim.lsp.config("fake", {
    filetypes = { "lua" },
    cmd = function()
      return {
        request = function(method, params, callback)
          if method == "initialize" then
            callback(nil, { capabilities = { definitionProvider = true, referencesProvider = true, positionEncoding = "utf-16" } })
          elseif method == "textDocument/definition" then
            asked = params
            empty_answers = empty_answers - 1
            callback(nil, empty_answers < 0 and {
              uri = vim.uri_from_fname(worktree .. target[1]),
              range = { start = { line = target[2], character = target[3] }, ["end"] = { line = target[2], character = target[3] + 1 } },
            } or {})
          elseif method == "textDocument/references" then
            asked_uses = params
            callback(nil, vim.tbl_map(function(use)
              return { uri = vim.uri_from_fname(worktree .. use[1]), range = { start = { line = use[2], character = use[3] or 0 }, ["end"] = { line = use[2], character = (use[3] or 0) + 1 } } }
            end, uses))
          end
          return true, 1
        end,
        notify = function() return true end,
        is_closing = function() return false end,
        terminate = function() end,
      }
    end,
  })
  vim.cmd("filetype on")
  eq(#vim.lsp.get_clients(), 0)
  vim.lsp.enable("fake")

  -- Someone edited the folder: the line moved down by one
  write(worktree .. "/src/cart.lua", "-- note\n" .. table.concat(by_path["src/cart.lua"].new_lines, "\n") .. "\n")
  keys("gg/added after 50<CR>3l")
  local spot, win = vim.api.nvim_win_get_cursor(0), vim.api.nvim_get_current_win()
  keys("gd")
  local function floating()
    return vim.api.nvim_win_get_config(0).relative ~= ""
  end
  wait("definition", floating)
  eq(asked.position, { line = 51, character = 3 })
  eq(vim.bo[vim.fn.bufnr(worktree .. "/src/cart.lua")].buflisted, false) -- or it is in the next session
  assert(asked.textDocument.uri:find("src/cart.lua", 1, true))
  eq({ vim.api.nvim_win_get_cursor(0), line() }, { { 2, 0 }, "y" })
  eq(vim.trim(vim.api.nvim_win_get_config(0).title[1][1]), "src/helper.lua")
  -- From there on to another file, and back step by step
  write(worktree .. "/src/other.big", "1\n2\n3\n")
  target = { "/src/other.big", 2, 0 }
  keys("gd")
  wait("definition of the definition", function()
    return line() == "3"
  end)
  assert(asked.textDocument.uri:find("src/helper.lua", 1, true))
  target = { "/src/helper.lua", 0, 0 } -- no server starts for other.big by itself
  keys("gd")
  wait("definition from a file without a server", function()
    return vim.api.nvim_win_get_config(0).title[1][1]:find("helper.lua", 1, true)
  end)
  assert(asked.textDocument.uri:find("src/other.big", 1, true))
  keys("<C-o>")
  eq(line(), "3")
  keys("<C-o>")
  eq({ floating(), line() }, { true, "y" })
  keys("<C-o>")
  eq({ floating(), vim.api.nvim_get_current_win(), vim.api.nvim_win_get_cursor(0) }, { false, win, spot })
  -- From there into the review
  target = { "/src/helper.lua", 1, 0 }
  keys("gd")
  wait("definition", floating)
  target = { "/src/cart.lua", 10, 0 }
  keys("gd")
  wait("definition in the review", function()
    return line() == "line ten"
  end)
  wait("floating window closed", function()
    return not vim.iter(vim.api.nvim_tabpage_list_wins(0)):any(function(w)
      local config = vim.api.nvim_win_get_config(w)
      return config.relative ~= "" and config.focusable
    end)
  end)
  keys("<C-o>")
  eq(vim.api.nvim_win_get_cursor(0), spot)
  -- Open it as a file
  target = { "/src/helper.lua", 1, 0 }
  keys("gd")
  wait("definition", floating)
  keys("<CR>")
  becomes("helper.lua")
  eq(vim.api.nvim_win_get_cursor(0), { 2, 0 })
  eq(vim.wo.scrollbind, false)
  eq(vim.wo.winbar, "")
  becomes("helper.lua")
  keys("<C-o>")
  wait("back in the review", function()
    return #vim.api.nvim_tabpage_list_wins(0) == 4 -- one is the line between the halves
  end)
  eq(vim.api.nvim_get_current_win(), win)
  eq(vim.api.nvim_win_get_cursor(0), spot)
  eq(line(), "added after 50")

  -- A definition in a file of the merge request: stays in the review, and shows the line if it is hidden
  local from = vim.fn.line(".")
  target = { "/src/cart.lua", 30, 5 } -- one line further down in the folder, see above
  eq(vim.fn.search("^line 30$", "nw"), 0)
  keys("gd")
  wait("definition in the review", function()
    return line() == "line 30"
  end)
  becomes("files old new")
  eq({ vim.api.nvim_get_current_win(), vim.fn.col(".") }, { win, 6 })
  assert(vim.fn.line(".") < vim.fn.line("$"))
  keys("<C-o>")
  eq(line(), "added after 50")
  assert(vim.fn.line(".") > from, "the lines above are shown now")

  -- On the definition itself: what uses it, if the setting is on
  local select, offered = vim.ui.select, nil
  local choice = 1
  vim.ui.select = function(items, opts, on_choice)
    offered = vim.tbl_map(opts.format_item, items)
    table.insert(offered, 1, opts.prompt)
    local at = vim.api.nvim_win_get_cursor(0)
    vim.api.nvim_win_set_cursor(0, { at[1], math.max(0, at[2] - 1) }) -- as closing a picker in insert mode does
    on_choice(items[choice])
  end
  target = { "/src/cart.lua", 51, 3 } -- where the cursor is
  uses = { { "/src/helper.lua", 1 }, { "/src/cart.lua", 51, 3 }, { "/src/cart.lua", 10 }, { "/src/helper.lua", 1 } }
  keys("gd")
  wait("a use in the review", function() return line() == "line ten" end)
  eq(asked_uses.context, { includeDeclaration = false })
  eq(offered, { "2 uses (● in this review)", "● src/cart.lua:11  line ten", "  src/helper.lua:2  y" })
  keys("<C-o>")
  eq({ line(), vim.fn.col(".") }, { "added after 50", 4 })
  choice = 2
  keys("gd")
  wait("a use elsewhere", floating)
  eq(line(), "y")
  keys("<C-o>")
  -- Imports are left out, but not if there is nothing else
  local lsp = require("better-review.lsp")
  local import_finder = lsp.import_finder
  lsp.import_finder = function()
    return function(path) return vim.endswith(path, "helper.lua") end
  end
  offered = nil
  keys("gd")
  wait("the only use that is no import", function() return line() == "line ten" end)
  eq(offered, nil)
  keys("<C-o>")
  uses = { { "/src/helper.lua", 0 }, { "/src/helper.lua", 1 } }
  keys("gd")
  wait("only imports", floating)
  eq(offered, { "2 uses", "src/helper.lua:1  x", "src/helper.lua:2  y" })
  lsp.import_finder = import_finder
  target, uses, offered = { "/src/helper.lua", 1, 0 }, { { "/src/helper.lua", 0 } }, nil
  keys("gd") -- in the floating window, and there is only one: goes there
  wait("the only use", function() return line() == "x" end)
  eq(offered, nil)
  keys("<C-o>")
  eq(line(), "y")
  uses, messages = {}, {}
  keys("gd")
  wait("no use", function() return said("nothing uses it") end)
  keys("<C-o>")
  eq({ floating(), line() }, { false, "added after 50" })
  target = { "/src/helper.lua", 1, 0 } -- not on a definition: as ever
  keys("gd")
  wait("definition", floating)
  keys("<C-o>")
  vim.ui.select = select

  messages = {}
  keys("k<Tab><Tab>")
  eq(line(), "line 50")
  keys("gd")
  assert(said("This line was removed"))
end)

test("an agent writes comments on lines, here or on GitLab", function()
  local drafts, id = require("better-review.drafts"), "gitlab.example.com/acme/web/shop!5"
  eq(drafts.all(id), {})
  local function run(list, ...)
    local result = vim.system({ vim.v.progpath, "--clean", "--headless", "-l", root .. "/comment.lua", ... }, { cwd = repo, stdin = vim.json.encode(list) }):wait()
    return result.code, result.stdout .. result.stderr
  end
  local cart = "src/cart.lua"
  local good = { path = cart, line = 51, from = 50, code = "added after 50", body = "Bug 1 of 2: fixed here" }
  local before = #posts()
  -- One is wrong: none is written
  for want, wrong in pairs({
    ["says: line ten"] = { path = cart, line = 10, code = "line 10", body = "x" },
    [cart .. ":30 (new side) is not in"] = { path = cart, line = 30, code = "line 30", body = "x" },
    [cart .. ":10-50 (new side) is not in"] = { path = cart, from = 10, line = 50, code = "line 50 changed", body = "x" },
    ["src/helper.lua is not changed"] = { path = "src/helper.lua", line = 1, code = "x", body = "x" },
    ["no body"] = { path = cart, line = 10, code = "line ten", body = " " },
  }) do
    local code, out = run({ good, wrong }, "5")
    eq({ code, out:find("Comment 2: ", 1, true) ~= nil, out:find(want, 1, true) ~= nil }, { 1, true, true })
  end
  eq((run({ good }, "https://gitlab.example.com/other/thing/-/merge_requests/5")), 1)
  eq({ #drafts.all(id), #posts() }, { 0, before })

  local code, out = run({ good, { path = cart, line = 10, code = "line ten", body = "Bug 2 of 2" }, { path = cart, line = 90, side = "old", code = "line 90", body = "Removed" }, { body = "All of it" } }, "5")
  eq({ code, out }, { 0, "4 comments written, only on this computer\n" })
  eq({ #drafts.all(id), #drafts.open(id), #drafts.open(id, true), #posts() }, { 4, 0, 0, before })
  local first = drafts.all(id)[1]
  -- What the user says below one goes to an agent, but not to GitLab
  drafts.save(id, { id = "mine", reply_to = first.id, body = "why?", at = first.at })
  eq({ #drafts.open(id), vim.tbl_map(function(d) return d.id end, drafts.open(id, true)) }, { 0, { first.id } })
  eq(drafts.answer(drafts.file(id), first.id, "because"), true)

  open("5")
  local function has(text) return vim.fn.search("\\V" .. text, "nw") > 0 end
  wait("the comments", function() return has("Claude · just now · lines 50-51") and has("Bug 2 of 2") and has("All of it") and has("because") end)
  assert(vim.iter(vim.api.nvim_tabpage_list_wins(0)):any(function(win) -- in the half with the old code
    return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), "\n"):find("Removed", 1, true) ~= nil
  end))
  keys("gg/Bug 2 of 2<CR>")
  local confirm = vim.fn.confirm
  vim.fn.confirm = function() return 1 end
  keys("d")
  vim.fn.confirm = confirm
  eq({ has("Bug 2 of 2"), has("Bug 1 of 2") }, { false, true })
  for _, draft in ipairs(drafts.all(id)) do
    drafts.delete(id, draft)
  end
  wait("they are gone", function() return not has("Bug 1 of 2") end)

  code, out = run({ good, { path = cart, body = "the file" } }, "--post", "5")
  eq({ code, out, #drafts.all(id) }, { 0, "2 comments posted to GitLab\n", 0 })
  local sent = vim.list_slice(posts(), before + 1)
  eq({ #sent, sent[1].body, sent[1].position.new_line, sent[2].position.position_type }, { 2, "CLAUDE: Bug 1 of 2: fixed here", 51, "file" })
  code, out = run({ good, { path = cart, body = "refused" }, good }, "--post", "5")
  eq({ code, out:find("did not take comment 2", 1, true) ~= nil, out:find("Posted before that: 1", 1, true) ~= nil }, { 1, true, true })
end)

test("an existing folder on another commit is updated, but reported and left alone if something could get lost", function()
  keys("ggq") -- else it comes back in the left half
  sh(worktree, "git", "checkout", "-q", "--", ".")
  eq(sh(worktree, "git", "status", "--porcelain"), "?? src/other.big") -- of a test above
  sh(repo, "git", "checkout", "-q", "--detach", head)
  write(repo .. "/src/cart.lua", numbered(100, { [10] = "line ten", [70] = "newer" }))
  local newer = commit(repo, "newer")
  sh(repo, "git", "checkout", "-q", "main")
  write(temp .. "/mr.json", mr_json(newer))
  fake_wt(('echo \'{"action":"existing","path":"%s"}\'\n'):format(worktree))
  open("5") -- first shows the known commits, then the new ones
  wait("new commits", function()
    return vim.fn.search("^newer$", "nw") > 0
  end)
  wait("warning", function()
    return said("Not updated: it has changes that are not committed. Try again with S")
  end)
  local function at() return sh(worktree, "git", "rev-parse", "HEAD") end
  eq(at(), head)
  local select, offered = vim.ui.select, nil
  vim.ui.select = function(items, _, cb)
    offered = vim.iter(items):find(function(item) return item[1] == "Update the folder to the newest version" end)
    cb(offered)
  end
  messages = {}
  keys("S")
  wait("the reason", function() return said("Not updated: it has changes that are not committed") end)
  eq(at(), head)
  vim.uv.fs_rename(worktree .. "/src/other.big", temp .. "/other.big")
  keys("S")
  wait("folder", function() return list_text():find("folder: ready", 1, true) end)
  eq({ at(), sh(worktree, "git", "branch", "--show-current") }, { newer, "feature" })
  assert(said("The folder is at the newest version of !5"))
  vim.ui.select = function(items, _, cb) offered = vim.iter(items):find(function(item) return item[1]:find("Update the folder", 1, true) end) cb() end
  keys("S")
  eq(offered, nil) -- nothing to update anymore
  vim.ui.select = select
  keys("q")

  -- nothing in the way: moved without asking
  sh(worktree, "git", "reset", "-q", "--hard", head)
  open("5")
  wait("folder", function() return list_text():find("folder: ready", 1, true) end)
  eq({ at(), said("gd may be off") }, { newer, false })
  keys("q")
  sh(worktree, "git", "reset", "-q", "--hard", head) -- as the tests below know it
end)

test("a folder is only moved if nothing gets lost", function()
  local folder = temp .. "/moving"
  sh(repo, "git", "worktree", "add", "-q", folder, "-b", "moving", base)
  write(folder .. "/moving.txt", "1\n")
  local pushed = commit(folder, "before the rebase")
  local function pushes(sha) sh(repo, "git", "update-ref", "--create-reflog", "refs/remotes/origin/moving", sha) end
  local function update()
    local why, called
    require("better-review.git").update_folder({ remote = "origin" }, folder, head, "moving", function(result) why, called = result, true end)
    wait("answer", function() return called end)
    return why, sh(folder, "git", "rev-parse", "HEAD")
  end
  eq({ update() }, { "1 commit in it was never pushed", pushed })
  pushes(pushed)
  pushes(head) -- the rebased version
  write(folder .. "/moving.txt", "2\n")
  local own = commit(folder, "not pushed")
  eq({ update() }, { "1 commit in it was never pushed", own })
  sh(folder, "git", "checkout", "-q", "--detach", pushed)
  eq({ update() }, { "no branch is checked out there, maybe a rebase is running", pushed })
  sh(folder, "git", "checkout", "-q", "-B", "moving", pushed)
  eq({ (update()) or "moved", sh(folder, "git", "rev-parse", "moving") }, { "moved", head })
  sh(repo, "git", "worktree", "remove", folder)
  sh(repo, "git", "branch", "-q", "-D", "moving")
  sh(repo, "git", "update-ref", "-d", "refs/remotes/origin/moving")
end)

test("picking commits: always in a row", function()
  local commits = require("better-review.commits")
  local toggle, step = commits.toggle, commits.step
  eq(toggle(nil, 3, 5), { 3, 3 }) -- all were shown: only this one
  eq(toggle({ 3, 3 }, 1, 5), { 1, 3 }) -- fills the gap
  eq(toggle({ 2, 3 }, 5, 5), { 2, 5 })
  eq(toggle({ 1, 3 }, 5, 5), nil) -- that is all
  eq(toggle({ 1, 4 }, 1, 5), { 2, 4 })
  eq(toggle({ 1, 4 }, 4, 5), { 1, 3 })
  eq(toggle({ 1, 4 }, 3, 5), { 1, 2 })
  eq(toggle({ 2, 2 }, 2, 5), nil)
  eq({ step(nil, 1, 3), step({ 3, 3 }, 1, 3), step({ 1, 1 }, -1, 3), step(nil, -1, 3) }, { { 3, 3 }, { 2, 2 }, { 2, 2 }, { 1, 1 } })
  eq({ step({ 1, 1 }, 1, 3) or "all", step({ 3, 3 }, -1, 3) or "all" }, { "all", "all" })
  eq(commits.only(1, 1, 1), nil)
  eq({ commits.only(4, 2, 5), commits.only(1, 5, 5) or "all" }, { { 2, 4 }, "all" })
end)

test("picked commits stay when there are new ones", function()
  local keep = require("better-review.commits").keep
  local list = { { sha = "e" }, { sha = "d" }, { sha = "c" }, { sha = "b" }, { sha = "a" } } -- "c" was the newest
  eq({ keep({ 1, 2 }, list, "c") }, { { 1, 4 }, 2 }) -- the new ones too
  eq({ keep({ 2, 2 }, list, "c") }, { { 4, 4 }, 2 })
  eq({ select(1, keep(nil, list, "c")), select(2, keep(nil, list, "c")) }, { nil, 2 })
  eq({ keep({ 1, 1 }, list, "e") }, { { 1, 1 }, 0 })
  eq(select("#", keep({ 1, 1 }, list, "gone")), 2)
  eq(keep({ 1, 1 }, list, "gone"), nil)
  eq(keep({ 2, 4 }, list, "c"), nil) -- the oldest are not in it anymore
end)

test("where a line is in another version", function()
  local map = require("better-review.commits").map
  local function all(from, to)
    local at = map(from, to)
    return vim.iter(ipairs(from)):map(function(i)
      return at(i) or 0
    end):totable()
  end
  eq(all({ "a", "}", "b", "}" }, { "x", "a", "}", "b", "}" }), { 2, 3, 4, 5 })
  eq(all({ "a", "b", "c", "d" }, { "a", "d" }), { 1, 0, 0, 2 })
  eq(all({ "a", "b", "c" }, { "a", "B", "b2", "c" }), { 1, 0, 4 })
  eq(all({ "a" }, {}), { 0 })
  eq(all({ "a", "b" }, { "a", "b" }), { 1, 2 })
end)

test("comments in the version of some commits", function()
  local place = require("better-review.commits").place
  local full = { { path = "a", old_lines = { "1", "2" }, new_lines = { "0", "1", "2" } } }
  local shown = { { path = "a", old_lines = { "2" }, new_lines = { "1", "2" } } }
  local version = { base = "b2", head = "h1" }
  local function at(thread)
    local out, elsewhere = place({ vim.tbl_extend("keep", thread, { path = "a", side = "new" }) }, full, shown, version)
    return out[1] and { out[1].line, out[1].from, out[1].first and "first" } or elsewhere
  end
  local first = { side = "old", line = 1 }
  eq(at({ line = 3, from = 2, first = first }), { 2, 1 })
  eq(at({ line = 1 }), 1) -- that line is not in there
  eq(at({ line = 1, side = "old" }), 1)
  eq(at({ line = 2, outdated = true }), 1)
  eq(at({ line = 9, outdated = true, origin = { base = "b2", head = "h1", line = 1, first = first } }), { 1, nil, "first" })
  eq(at({ line = 9, outdated = true, origin = { base = "b1", head = "h1", line = 1, first = first } }), { 1 })
  eq(at({ path = "gone", line = 1 }), 1)
  eq(#place({ { id = "about everything" } }, full, shown, version), 1)
end)

test("shows only some commits, and loses no comment and no mark", function()
  vim.g.review_hide_commits = nil
  sh(repo, "git", "checkout", "-q", "--detach", head)
  local lines = numbered(100, { [10] = "line ten, again", [50] = { "line 50 changed", "added after 50", "added too" }, [90] = {} })
  write(repo .. "/src/cart.lua", "top 1\ntop 2\n" .. lines)
  local second = commit(repo, "second")
  write(repo .. "/src/added.lua", "x\ny\nz\n")
  local third = commit(repo, "third")
  local folder = temp .. "/reviews/third"
  sh(repo, "git", "checkout", "-q", "main")
  sh(repo, "git", "worktree", "add", "-q", "--detach", folder, third)
  write(temp .. "/mr.json", mr_json(third))
  write(temp .. "/discussions.json", vim.json.encode({ { id = "t1", notes = { {
    author = { name = "Ann" }, created_at = "2020-01-01T00:00:00Z", body = "on sixty", system = false,
    position = { new_path = "src/cart.lua", old_path = "src/cart.lua", old_line = 60, new_line = 64, base_sha = base, head_sha = third },
  } } } }))
  messages = {}
  vim.cmd("Review 5")
  local function has(text)
    return vim.fn.search("\\V" .. text, "nw") > 0
  end
  wait("new commits and comments", function()
    return has("line ten, again") and has("on sixty") and list_text():find("ready", 1, true)
  end)
  local view = vim.api.nvim_get_current_win()
  local function box()
    return vim.tbl_map(function(l)
      return (l:gsub("%x%x%x%x%x%x%x+", "#"))
    end, vim.api.nvim_buf_get_lines(vim.fn.bufnr("review://commits/"), 0, -1, false))
  end
  local function bar()
    return vim.api.nvim_eval_statusline(vim.wo[view].winbar, { winid = view, use_winbar = true }).str
  end
  local function box_line() -- what is on, and which commits: always there, no matter how many files are open
    local win = vim.fn.bufwinid("review://commits/")
    return vim.api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true }).str
  end
  eq(box(), { " ✓ #  third", " ✓ #  second", " ✓ #  change" })
  vim.g.review_fold_tests = true
  assert(box_line():find("Commits .* tests ") and not bar():find(" tests ", 1, true), box_line())
  vim.g.review_fold_tests = nil
  eq(#vim.api.nvim_tabpage_list_wins(0), 5) -- list, both halves, their divider, box

  -- With one file, the line above it does not say it again
  assert(bar():find("+", 1, true), bar())
  keys("zo")
  eq(vim.wo[view].winbar, "")
  assert(box_line():find("file 1 of", 1, true), box_line())
  package.loaded["winbuf.render"] = { tabs = function() return {} end } -- then that is in its row, and the line goes
  keys("zozo")
  eq({ vim.wo[view].winbar, vim.fn.getwininfo(view)[1].winbar }, { "", 0 })
  keys("zszs")
  eq(vim.wo[view].winbar, "")
  keys("zo")
  assert(vim.wo[view].winbar ~= "")
  package.loaded["winbuf.render"] = nil
  local function above(text)
    local at = vim.fn.search("\\V" .. text, "nw")
    return vim.fn.getline(at - 2)
  end
  keys("]g") -- the oldest
  wait("the first commit", function()
    return has("line ten\\$")
  end)
  eq(box(), { "   #  third", "   #  second", " ✓ #  change" })
  assert(box_line():find("1 of 3 commits", 1, true), box_line())
  eq(above("on sixty"), "line 60")
  local shown_threads, ui_select = require("better-review.commits").place, vim.ui.select
  require("better-review.commits").place = function() return {}, 1 end -- as if it was on a line of a later commit
  vim.cmd("Review 5")
  wait("left out", function() return not has("on sixty") end)
  vim.ui.select = function(items, _, cb) cb(items[1]) end
  keys("A")
  vim.ui.select, require("better-review.commits").place = ui_select, shown_threads
  assert(has("on sixty") and said("not in the commits you picked") and line():find("Ann", 1, true), line())
  eq(box()[1], " ✓ #  third")
  keys("]g")
  wait("the first commit again", function() return has("line ten\\$") end)

  -- A comment on a line that a later commit changes, one on a line that only moves
  keys("R")
  for text, where in pairs({ gone = "line ten", moved = "line 48" }) do
    vim.fn.search("^" .. where .. "$", "w")
    keys("c")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
    keys("<CR>")
    assert(has(text), text)
  end
  keys("gg/^line ten$<CR>gd")
  assert(said("Newer commits changed this line"))
  vim.fn.search("^src/cart.lua", "w")
  keys("r")
  assert(list_text():find("✓ M cart.lua", 1, true), list_text())

  keys("]g") -- the second one
  wait("the second commit", function()
    return has("top 1") and not has("added too")
  end)
  assert(not has("│ gone ") and list_text():find("1 comment on other commits", 1, true), list_text())
  assert(list_text():find("▢ M cart.lua", 1, true), list_text())
  keys("]g]g")
  wait("all commits", function()
    return has("on sixty") and has("on an older version")
  end)
  assert(not box_line():find("of 3 commits", 1, true))
  assert(list_text():find("▢ M cart.lua 2/4", 1, true), list_text()) -- only a part was reviewed
  assert(has("│ gone ") and has("on an older version"))
  keys("[g[g[g[g")
  wait("all commits again", function()
    return box()[1] == " ✓ #  third" and box()[3] == " ✓ #  change" and has("on sixty")
  end)

  local before = #posts() -- sent while all commits are shown
  local select = vim.ui.select
  vim.ui.select = function(items, _, cb)
    cb(vim.iter(items):find(function(item)
      return item[1] == "Post them to GitLab"
    end))
  end
  keys("S")
  vim.ui.select = select
  wait("sent", function()
    return said("Sent 2 comments")
  end)
  local by_text = {}
  for i = before + 1, #posts() do
    by_text[posts()[i].body] = posts()[i].position
  end
  eq({ by_text.gone.base_sha, by_text.gone.head_sha, by_text.gone.new_line }, { base, head, 10 })
  eq({ by_text.moved.head_sha, by_text.moved.new_line }, { third, 50 })

  keys("gc")
  eq(vim.bo.filetype, "review-commits")
  vim.v.errmsg = ""
  keys("gcgcgcVgc<Esc>gc") -- not nvim's own key for comments, which fails here
  eq(vim.v.errmsg, "")
  keys("<C-o>")
  eq(vim.api.nvim_get_current_win(), view)
  keys("gc")
  eq(vim.bo.filetype, "review-commits")
  keys("gg<CR>") -- only the newest
  wait("the newest", function()
    return #vim.tbl_filter(function(l) return l:find("✓", 1, true) end, box()) == 1 and list_text():find("added.lua", 1, true) and not list_text():find("cart.lua", 1, true)
  end)
  keys("j<Space>")
  eq(box(), { " ✓ #  third", " ✓ #  second", "   #  change" })
  keys("GVk<Space>") -- selected ones
  eq(box(), { "   #  third", " ✓ #  second", " ✓ #  change" })
  eq(vim.fn.mode(), "n")
  keys("a<Esc>")
  eq(vim.api.nvim_get_current_win(), view)
  keys("zc")
  eq(#vim.api.nvim_tabpage_list_wins(0), 4)
  eq(require("better-review.store").read("settings").hide_commits, true)
  keys("zc")
  eq(#vim.api.nvim_tabpage_list_wins(0), 5)
  keys("zs") -- one column: list, code, box
  eq(#vim.api.nvim_tabpage_list_wins(0), 3)
  keys("]g")
  wait("the first commit in one column", function()
    return has("cart.lua [M] ✓") -- the mark from before
  end)
  vim.fn.search("^▶ src/cart.lua", "w") -- closed by its mark
  keys("<CR>")
  assert(has("line ten\\$"))
  eq(above("on sixty"), "line 60")
  keys("zs[g")
  eq(#vim.api.nvim_tabpage_list_wins(0), 5)
  keys("q")
end)

test("up to which commit the user has reviewed", function()
  local reviewed = require("better-review.commits").reviewed
  local list = { { sha = "4" }, { sha = "3" }, { sha = "2" }, { sha = "1" } }
  eq(reviewed(list, nil, { head = "4" }), "4") -- all were shown
  eq(reviewed(list, "2", { head = "4" }), "4")
  eq(reviewed(list, "4", { head = "4" }), nil)
  eq(reviewed(list, nil, { head = "1", picked = { 4, 4 } }), "1")
  eq(reviewed(list, nil, { head = "2", picked = { 3, 3 } }), nil) -- "1" was never shown
  eq(reviewed(list, "1", { head = "3", picked = { 2, 3 } }), "3")
  eq(reviewed(list, "1", { head = "4", picked = { 1, 1 } }), nil)
  eq(reviewed(list, "3", { head = "2", picked = { 3, 4 } }), nil) -- never back
  eq(reviewed(list, "3", { head = "4", picked = { 1, 3 } }), "4")
  eq(reviewed(list, "gone", { head = "4", picked = { 1, 1 } }), nil)
  eq(reviewed(list, "4", { head = "3" }), nil) -- another one is on screen than GitLab has by now
  eq(reviewed({}, nil, { head = "4" }), nil)
end)

test("after a rebase, what makes the same change is still reviewed", function()
  local store, id = require("better-review.store"), "gitlab.example.com/acme/web/shop!6"
  local before = table.concat(vim.fn.readfile(temp .. "/mr.json"), "\n")
  local other = temp .. "/rebase"
  sh(temp, "git", "clone", "-q", repo, other)
  ---@param upstream table lines of cart.lua that the target branch has changed
  ---@param more fun()? changes the files, for a new commit on top
  local function rebase(upstream, more)
    sh(other, "git", "checkout", "-q", "--detach", base)
    write(other .. "/src/cart.lua", numbered(100, upstream))
    local onto = commit(other, "upstream")
    sh(other, "git", "-c", "user.name=t", "-c", "user.email=t@example.com", "cherry-pick", head)
    if more then
      more()
      commit(other, "more")
    end
    local new = sh(other, "git", "rev-parse", "HEAD")
    sh(repo, "git", "fetch", "-q", "--no-write-fetch-head", other, new)
    write(temp .. "/mr.json", vim.json.encode({ title = "Rebased", diff_refs = { base_sha = onto, start_sha = onto, head_sha = new } }))
    return new
  end
  local function not_marked()
    messages = {}
    vim.cmd("Review 6")
    wait("diff", function() return list_text():find("cart.lua", 1, true) and list_text():find("zz_after", 1, true) end)
    local _, view = debug.getupvalue(vim.fn.maparg("r", "n", false, true).callback, 2)
    return vim.tbl_map(function(file) return file.path end, vim.tbl_filter(function(file) return not file.reviewed end, view.files)), view
  end
  local function last()
    return store.read(id, "reviewed").head
  end

  local new = rebase({ [75] = "upstream" }) -- in a file of the merge request too, but far from its changes
  eq(#not_marked(), #files)
  eq(last(), nil) -- never reviewed
  keys("q")
  store.write(id, "reviewed", { head = head })
  eq(not_marked(), {})
  eq({ last(), said("still reviewed"), said("are gone") }, { new, true, false })
  keys("q")

  -- One more commit, and the target branch has changed a line right next to a change
  store.write(id, nil, vim.empty_dict())
  store.write(id, "reviewed", { head = head })
  rebase({ [12] = "upstream" }, function() write(other .. "/src/added.lua", "x\ny\nz\n") end)
  eq(not_marked(), { "src/added.lua", "src/cart.lua" })
  eq({ last(), said("are gone (a rebase?)") }, { head, true })
  local _, view = not_marked()
  require("better-review.marks").set(id, view.files[1], false) -- the user wants to see it again
  local again = view.files[1].path
  keys("q")
  assert(vim.tbl_contains(not_marked(), again), "it is only marked once")
  keys("q")
  store.write(id, "reviewed", { head = head })
  rebase({ [76] = "upstream" }, function() os.remove(other .. "/src/added.lua") end)
  eq(not_marked(), {})
  eq(last(), head) -- a file is not in it any more: the user has not seen that
  keys("q")
  store.write(id, "reviewed", { head = ("0"):rep(40) }) -- not even here any more
  not_marked()
  assert(said("are gone (a rebase?)"))
  keys("ggrr") -- all files are reviewed again: that is noted, and u takes it back too
  assert(last() and last() ~= ("0"):rep(40), last())
  keys("u")
  eq(last(), ("0"):rep(40))
  keys("q")
  store.write(id, "reviewed", vim.empty_dict())
  store.write(id, nil, vim.empty_dict())
  write(temp .. "/mr.json", before)
end)

test("shows only the commits since the last review, and goes back to the line", function()
  local store, id = require("better-review.store"), "gitlab.example.com/acme/web/shop!5"
  local log = vim.split(sh(repo, "git", "log", "--format=%H", vim.json.decode(io.open(temp .. "/mr.json"):read("*a")).diff_refs.head_sha), "\n")
  local function has(text)
    return vim.fn.search("\\V" .. text, "nw") > 0
  end
  local function review(text)
    messages = {}
    vim.cmd("Review 5")
    wait(text, function()
      return has(text) and list_text():find("ready", 1, true) ~= nil
    end)
  end
  local function shown()
    return table.concat(vim.tbl_map(function(l)
      return l:sub(2, 2) == " " and "-" or "x"
    end, vim.api.nvim_buf_get_lines(vim.fn.bufnr("review://commits/"), 0, -1, false)))
  end
  local function last()
    return store.read(id, "reviewed").head
  end
  vim.g.review_one_column = false
  store.write(id, "mode", { review = false })
  store.write(id, "place", vim.empty_dict())
  store.write(id, nil, vim.empty_dict()) -- the changes marked in the tests before would be one line

  store.write(id, "reviewed", { head = log[3] })
  review("top 1")
  eq({ shown(), said("2 new commits since your last review") }, { "xx-", true })
  eq(vim.api.nvim_win_get_cursor(0)[1], 1)
  keys("q")
  eq(last(), log[3]) -- looking is no review
  store.write(id, "reviewed", { head = log[2] })
  review("added.lua")
  eq({ shown(), said("1 new commit since") }, { "x--", true })
  keys("}r") -- it is the only file here
  eq(last(), log[1])
  keys("rq")

  review("added too")
  eq({ shown(), said("since your last review") }, { "xxx", false })
  store.write(id, "reviewed", { head = ("0"):rep(40) })
  keys("q")
  review("added too")
  eq({ shown(), said("are gone (a rebase?)") }, { "xxx", true })
  -- A single comment is none, all files marked is one; with some commits shown only if none before them are skipped
  local function post()
    keys("c")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "hello" })
    local count = #vim.fn.readfile(temp .. "/posts.log")
    keys("<CR>")
    wait("posted", function()
      return #vim.fn.readfile(temp .. "/posts.log") > count and not has("on its way")
    end)
    vim.wait(100)
  end
  store.write(id, "reviewed", vim.empty_dict())
  keys("[g")
  wait("the newest", function() return shown() == "x--" and not has("added too") end)
  vim.fn.search("^z$")
  keys("r")
  eq(last(), nil)
  keys("r]g")
  wait("all", function() return shown() == "xxx" and has("added too") end)
  vim.fn.search("^added too$")
  post()
  eq(last(), nil)
  local marked = store.read(id)
  store.write(id, nil, vim.empty_dict())
  keys("q")
  review("added too")
  local _, view = debug.getupvalue(vim.fn.maparg("r", "n", false, true).callback, 2)
  keys("gg")
  for _ = 1, #view.files do
    eq(last(), nil)
    keys("r") -- goes on to the next one
  end
  eq(last(), log[1])
  store.write(id, nil, marked)
  keys("q")
  review("added too")

  -- The place: an added line, a hidden one that was unfolded, a removed one in the left half
  local function back(where, prepare)
    if prepare then
      prepare()
    end
    keys("gg/" .. where .. "<CR>")
    keys("q")
    review("added.lua")
    return line()
  end
  eq(back("^added too$"), "added too")
  eq(back("^line 30$", function()
    vim.fn.search("^  ⋯ .* hidden", "w")
    while not has("line 30\\$") do
      keys("<CR>")
      vim.fn.search("^  ⋯ .* hidden")
    end
  end), "line 30")
  eq(back("^line 50$", function()
    vim.api.nvim_set_current_win(vim.fn.bufwinid(vim.fn.bufnr("review://old/")))
  end), "line 50")
  assert(vim.fn.bufname():find("review://old/", 1, true))
  vim.api.nvim_set_current_win(vim.fn.bufwinid(vim.fn.bufnr("review://new/")))
  keys("zs")
  eq(back("^line 50$"), "line 50")
  keys("zs")

  -- The line is gone, the file is gone, new commits
  local function reopened(place, text)
    keys("q")
    store.write(id, "place", place)
    review(text or "added too")
    return vim.api.nvim_win_get_cursor(0)[1], line()
  end
  local _, near = reopened({ path = "src/cart.lua", side = "new", line = 52, text = "not there" })
  eq(near, "line 50 changed")
  eq(reopened({ path = "gone.lua", side = "new", line = 3, text = "x" }), 1)
  store.write(id, "reviewed", { head = log[2] })
  eq(reopened({ path = "src/cart.lua", side = "new", line = 52, text = "line 50 changed" }, "added.lua"), 1)
  vim.fn.search("^y$")
  vim.api.nvim_exec_autocmds("VimLeavePre", { group = "better-review.leave" })
  eq(store.read(id, "place").text, "y")
  keys("q")
end)

test("the overview: how far the user is, with only real code or with all", function()
  local progress, store = require("better-review.progress"), require("better-review.store")
  local id, before = "progress!1", vim.g.review_real_code
  local function last(head)
    local out = {}
    for _, on in ipairs({ true, false }) do
      vim.g.review_real_code = on
      table.insert(out, progress.last(id, head) or "never")
    end
    return out
  end
  local function count(head, files, all, taken)
    progress.count(id, head, vim.tbl_map(function(file) return { path = file:sub(2), reviewed = file:sub(1, 1) == "+" } end, files), function(file)
      return file.path ~= "docs"
    end, all, taken)
  end
  eq(last("one"), { "never", "never" })
  count("one", { "-a", "-docs" }, true)
  eq(last("one"), { "never", "never" })
  count("one", { "+a", "-docs" }, true)
  eq(last("one"), { "one", "never" })
  eq(last("two"), { "one", "never" }) -- new commits
  count("one", { "-a", "-docs" }, true, true) -- took the mark away
  eq(last("one"), { "never", "never" })
  count("one", { "+a", "+docs" }, false) -- only some commits are shown
  eq(last("one"), { "never", "never" })
  count("one", { "+a", "+docs" }, true)
  eq(last("one"), { "one", "one" })
  count("two", { "-docs" }, true) -- nothing else to review
  eq(last("two"), { "never", "never" })

  store.write(id, "reviewed", { head = "three" }) -- done one push at a time, or in an older version of the plugin
  eq(last("three"), { "three", "three" })
  count("three", { "-a" }, true)
  eq(last("three"), { "three", "three" })
  count("three", { "-a" }, true, true)
  eq(last("three"), { "never", "never" })
  eq(last("four"), { "three", "three" })
  count("four", { "-a" }, true)
  eq(last("four"), { "three", "three" })

  -- In a review
  id = "gitlab.example.com/acme/web/shop!5"
  local kept = { [""] = store.read(id), reviewed = store.read(id, "reviewed") }
  local real_code = require("better-review.real_code")
  local has_code = real_code.has_code
  real_code.has_code = function(file) return vim.fs.basename(file.path) ~= "added.lua" end
  for _, kind in ipairs({ "", "reviewed", "open", "place" }) do
    store.write(id, kind ~= "" and kind or nil, vim.empty_dict())
  end
  local head = vim.json.decode(io.open(temp .. "/mr.json"):read("*a")).diff_refs.head_sha
  vim.g.review_real_code = true
  vim.cmd("Review 5")
  wait("counted", function() return store.read(id, "open").head == head end)
  eq(last(head), { "never", "never" })
  vim.g.review_real_code = true
  local _, view = debug.getupvalue(vim.fn.maparg("r", "n", false, true).callback, 2)
  local code = #vim.tbl_filter(real_code.has_code, view.files)
  assert(code > 0 and code < #view.files, code)
  keys("gg")
  for _ = 1, code do
    eq(progress.last(id, head), nil)
    keys("r")
  end
  assert(list_text():find(("ALL %d REVIEWED"):format(code), 1, true), list_text())
  eq(last(head), { head, "never" })
  keys("u")
  eq(last(head), { "never", "never" })
  vim.g.review_real_code = true
  keys("r")
  eq(last(head), { head, "never" })
  view.review:reset()
  eq(last(head), { "never", "never" })
  keys("u")
  eq(last(head), { head, "never" })
  keys("q")
  real_code.has_code, vim.g.review_real_code = has_code, before
  store.write(id, nil, next(kept[""]) and kept[""] or vim.empty_dict())
  store.write(id, "reviewed", next(kept.reviewed) and kept.reviewed or vim.empty_dict())
  store.write(id, "open", vim.empty_dict())
end)

test("coming back to a review looks for new commits, and does not disturb", function()
  local store, id = require("better-review.store"), "gitlab.example.com/acme/web/shop!5"
  local before = io.open(temp .. "/mr.json"):read("*a")
  local old_head = vim.json.decode(before).diff_refs.head_sha
  sh(repo, "git", "checkout", "-q", "--detach", old_head)
  local function push(message)
    write(repo .. "/src/new.lua", message .. "\n")
    local sha = commit(repo, message)
    write(temp .. "/mr.json", mr_json(sha))
    return sha
  end
  local function back()
    vim.api.nvim_exec_autocmds("FocusGained", { group = "better-review.focus" })
  end
  local function box()
    return vim.api.nvim_buf_get_lines(vim.fn.bufnr("review://commits/"), 0, -1, false)
  end
  local function has(text)
    return vim.fn.search("\\V" .. text, "nw") > 0
  end
  local function asked()
    return #vim.fn.readfile(temp .. "/glab.log")
  end
  store.write(id, "reviewed", vim.empty_dict())
  store.write(id, "place", vim.empty_dict())
  messages = {}
  vim.cmd("Review 5")
  wait("ready", function() return has("added too") and list_text():find("ready", 1, true) end)
  local count = #box()

  -- Nothing new: the line stays, and the folder is left alone
  vim.fn.search("^added too$")
  local folders, before_asking = #vim.fn.readfile(temp .. "/wt.log"), asked()
  messages = {}
  back()
  back() -- one at a time
  wait("asked", function() return asked() >= before_asking + 2 end)
  vim.wait(200)
  eq({ line(), #box(), #messages, #vim.fn.readfile(temp .. "/wt.log") }, { "added too", count, 0, folders })

  -- New commits: they are there, the line stays
  push("fourth")
  back()
  wait("the new commit", function() return #box() == count + 1 and has("fourth") end)
  eq({ line(), said("1 new commit") }, { "added too", true })

  -- Only some commits: those stay, with the new one
  wait("the folder", function() return not list_text():find("preparing", 1, true) end)
  keys("[g")
  wait("only the newest", function() return not has("added too") end)
  push("fifth")
  back()
  wait("the next one", function() return #box() == count + 2 and has("fifth") end)
  eq(vim.tbl_map(function(l) return l:find("✓", 1, true) ~= nil end, vim.list_slice(box(), 1, 3)), { true, true, false })

  -- Not while a comment is written, then the next time
  keys("gg")
  vim.fn.search("^fifth$")
  push("sixth")
  local view = vim.api.nvim_get_current_win()
  before_asking = asked()
  back()
  keys("c")
  assert(vim.api.nvim_get_current_win() ~= view, "no comment window")
  wait("asked", function() return asked() > before_asking end)
  vim.wait(300)
  eq(#box(), count + 2)
  vim.api.nvim_win_close(0, true)
  vim.cmd.stopinsert()
  vim.api.nvim_set_current_win(view)
  back()
  wait("the last one", function() return #box() == count + 3 and has("sixth") end)

  -- GitLab does not answer: silent
  write(temp .. "/mr.json", "nonsense")
  messages = {}
  before_asking = asked()
  back()
  wait("asked", function() return asked() > before_asking end)
  vim.wait(300)
  eq({ messages, #box() }, { {}, count + 3 })
  keys("q")
  write(temp .. "/mr.json", before)
  store.write(id, "place", vim.empty_dict())
  sh(repo, "git", "checkout", "-q", "main")
end)

test("downloads missing commits without touching refs", function()
  local server, clone = temp .. "/server.git", temp .. "/clone"
  sh(temp, "git", "clone", "-q", "--bare", repo, server)
  sh(server, "git", "update-ref", "refs/merge-requests/5/head", head)
  sh(server, "git", "branch", "-qD", "feature")
  sh(temp, "git", "clone", "-q", "--no-local", server, clone)
  local refs = sh(clone, "git", "for-each-ref")
  local done, err
  git.ensure({ root = clone, remote = "origin" }, require("better-review.gitlab"), 5, { base, head }, function(e)
    done, err = true, e
  end)
  wait("fetch", function()
    return done
  end)
  eq(err, nil)
  sh(clone, "git", "cat-file", "-e", head)
  eq(sh(clone, "git", "for-each-ref"), refs)
end)

test("reviews local changes without a merge request, and leaves the repository alone", function()
  local dir, store = vim.uv.fs_realpath(temp) .. "/local one", require("better-review.store")
  local function has(text)
    return vim.fn.search("\\V" .. text, "nw") > 0
  end
  local function review(text)
    messages = {}
    vim.cmd("Review local")
    wait(text, function() return has(text) end)
  end
  vim.fn.mkdir(dir)
  vim.cmd.cd(dir)
  messages = {}
  vim.cmd("Review local")
  assert(said("not a git checkout"))
  sh(dir, "git", "init", "-qb", "main")
  vim.cmd("Review local")
  assert(said("no commits yet"))

  write(dir .. "/.gitignore", "*.log\n")
  write(dir .. "/edited.lua", numbered(30))
  write(dir .. "/gone.lua", "a\nb\n")
  write(dir .. "/before.lua", numbered(20))
  commit(dir, "base")
  review("Nothing here that is not in main") -- on the default branch, without a remote
  keys("q")

  sh(dir, "git", "checkout", "-qb", "feat/x")
  write(dir .. "/committed.lua", "in a commit\n")
  commit(dir, "first step")
  write(dir .. "/edited.lua", numbered(30, { [10] = "staged ten" }))
  sh(dir, "git", "add", "edited.lua")
  write(dir .. "/edited.lua", numbered(30, { [10] = "on disk ten" }))
  os.remove(dir .. "/gone.lua")
  os.rename(dir .. "/before.lua", dir .. "/after.lua")
  write(dir .. "/new dir/untracked.lua", "nobody knows me\n")
  write(dir .. "/noise.log", "ignored\n")
  write(dir .. "/.git/hooks/post-index-change", "#!/bin/sh\ntouch " .. temp .. "/hook\n", true)
  local function state()
    local out = {}
    for path, kind in vim.fs.dir(dir, { depth = 20 }) do
      out[path] = kind == "file" and vim.fn.sha256(vim.fn.readblob(dir .. "/" .. path)) or kind
    end
    return out
  end
  local before, calls = state(), #vim.fn.readfile(temp .. "/glab.log")

  store.write("local:" .. dir .. "!feat/x", "place", vim.empty_dict())
  review("on disk ten")
  eq({ has("nobody knows me"), has("in a commit"), has("ignored"), has("staged ten") }, { true, true, false, false })
  local list = list_text()
  for _, text in ipairs({ "not in main", "reviewed: 0 of 5", "committed.lua", "untracked.lua", "gone.lua", "after.lua" }) do
    assert(list:find(text, 1, true), text .. "\n" .. list)
  end
  assert(not list:find("before.lua", 1, true), list) -- a rename is one file
  local box = vim.api.nvim_buf_get_lines(vim.fn.bufnr("review://commits/"), 0, -1, false)
  eq({ #box, box[1]:find("not committed", 1, true) ~= nil, box[2]:find("first step", 1, true) ~= nil }, { 2, true, true })
  keys("[g")
  wait("only what is not committed", function() return has("on disk ten") and not has("in a commit") end)
  keys("[g")
  wait("one commit", function() return not has("on disk ten") and has("in a commit") end)
  keys("[g")
  wait("all", function() return has("on disk ten") and has("in a commit") end)

  -- Nothing for GitLab, but comments stay here
  for key, message in pairs({ R = "always stay here", D = "no description", x = "Go to a comment" }) do
    messages = {}
    keys(key)
    assert(said(message), key .. vim.inspect(messages))
  end
  vim.fn.search("on disk ten")
  keys("c")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "why ten?" })
  keys("<CR>")
  wait("comment", function() return has("why ten?") end)
  local choices
  local ui_select = vim.ui.select
  vim.ui.select = function(items, opts) choices = vim.tbl_map(opts.format_item, items) end
  keys("S")
  vim.ui.select = ui_select
  eq(choices, { "Tell an agent", "Chapterize", "Delete them" })

  -- After :restart
  local link = vim.g.ReviewOpen
  assert(not link:find(" ", 1, true), link)
  vim.fn.search("on disk ten")
  keys("r")
  assert(list_text():find("reviewed: 1 of 5", 1, true))
  eq(state(), before)
  eq(vim.uv.fs_stat(temp .. "/hook"), nil)
  keys("q")
  vim.g.ReviewOpen = link
  require("better-review").reopen()
  wait("again", function() return has("in a commit") end)

  -- Marks stay when the same code is committed, and go when it changes. The comment moves along.
  commit(dir, "second step")
  review("nobody knows me")
  wait("reviewed", function() return list_text():find("reviewed: 1 of 5", 1, true) end)
  write(dir .. "/edited.lua", "new first line\n" .. numbered(30, { [10] = "on disk ten" }))
  review("new first line")
  assert(list_text():find("reviewed: 0 of 5", 1, true))
  assert(has("why ten?"))
  keys("q")
  eq(#vim.fn.readfile(temp .. "/glab.log"), calls)
  vim.cmd.cd(repo)
end)

test("local changes made in the same second as the commit, and of the same size, are seen", function()
  local dir = vim.uv.fs_realpath(temp) .. "/same_second"
  vim.fn.mkdir(dir)
  sh(dir, "git", "init", "-qb", "main")
  sh(dir, "git", "config", "core.trustctime", "false") -- that time cannot be set here
  local path, second = dir .. "/a.lua", os.time() - 100
  write(path, "old\n")
  vim.uv.fs_utime(path, second, second)
  commit(dir, "base")
  write(path, "new\n")
  vim.uv.fs_utime(path, second, second)
  vim.uv.fs_utime(dir .. "/.git/index", second, second)
  local mr
  git.snapshot(dir, "main", function(err, result)
    assert(not err, err)
    mr = result
  end)
  wait("snapshot", function() return mr end)
  eq(mr.head ~= mr.commit, true)
end)

test("local changes are compared to the default branch on the remote", function()
  local server, clone = temp .. "/server2.git", temp .. "/clone2"
  sh(temp, "git", "clone", "-q", "--bare", repo, server)
  sh(temp, "git", "clone", "-q", server, clone)
  write(clone .. "/not_pushed.txt", "x\n")
  local last = commit(clone, "not pushed")
  local checkout = git.checkout(clone)
  eq({ checkout.branch, checkout.against }, { "main", "origin/main" })
  local mr
  git.snapshot(clone, checkout.against, function(err, result)
    assert(not err, err)
    mr = result
  end)
  wait("snapshot", function() return mr end)
  eq(mr, { base = sh(clone, "git", "rev-parse", "origin/main"), start = mr.base, head = last, commit = last, tree = sh(clone, "git", "rev-parse", "HEAD^{tree}") })
end)

test("what came after an agent was told, in the list of local commits", function()
  local since = require("better-review.commits").since
  local function shas(list, seen)
    return list and { seen, vim.tbl_map(function(c) return c.parent .. ">" .. c.sha end, list) }
  end
  local list = { { sha = "now", parent = "c2" }, { sha = "c2", parent = "c1" }, { sha = "c1", parent = "base" } }
  local mr = { base = "base", head = "now" }
  -- All was committed then: the new commits stay as they are
  eq(shas(since(list, mr, { base = "base", commit = "c1", head = "c1" })), { 3, { "c2>now", "c1>c2", "base>c1" } })
  -- Not all was
  eq(shas(since(list, mr, { base = "base", commit = "c1", head = "tree" })), { 2, { "tree>now", "c1>tree", "base>c1" } })
  eq(shas(since(list, mr, { base = "base", commit = "base", head = "tree" })), { 2, { "tree>now", "base>tree" } })
  -- Amended, rebased, nothing there yet
  eq(shas(since(list, mr, { base = "base", commit = "gone", head = "tree" })), { 2, { "tree>now", "base>tree" } })
  eq(since(list, mr, { base = "other", commit = "gone", head = "tree" }), nil)
  eq(select("#", since(list, mr, { base = "base", commit = "base", head = "base" })), 2)
  eq(select(2, since(list, mr, { base = "base", commit = "base", head = "base" })), nil)
end)

test("shows only what changed in local changes since an agent was told", function()
  local dir, store, agents = vim.uv.fs_realpath(temp) .. "/told", require("better-review.store"), require("better-review.agents")
  local id, tell, now = "local:" .. dir .. "!feat/x", agents.tell, true
  local function has(text) return vim.fn.search("\\V" .. text, "nw") > 0 end
  local function objects() return sh(dir, "sh", "-c", "find .git/objects -type f | sort | cksum; cksum .git/index; git for-each-ref") end
  agents.tell = function(_, _, _, done) if now then done() end end
  local function hand_over()
    local ui_select = vim.ui.select
    vim.ui.select = function(items, _, cb) cb(items[1]) end
    keys("S")
    vim.ui.select = ui_select
  end
  local function refresh() vim.api.nvim_exec_autocmds("FocusGained", {}) end
  local function comment(text)
    keys("c")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
    keys("<CR>")
    wait("comment", function() return has(text) end)
  end
  vim.fn.mkdir(dir)
  sh(dir, "git", "init", "-qb", "main")
  write(dir .. "/a.lua", numbered(60))
  write(dir .. "/gone.lua", "x\n")
  commit(dir, "base")
  sh(dir, "git", "checkout", "-qb", "feat/x")
  write(dir .. "/a.lua", numbered(60, { [10] = "mine ten" }))
  commit(dir, "first step")
  write(dir .. "/a.lua", numbered(60, { [10] = "mine ten", [40] = "mine forty" }))
  write(dir .. "/mine.lua", "not committed\n")
  vim.cmd.cd(dir)
  vim.cmd("Review local")
  wait("all", function() return has("mine forty") end)
  vim.fn.search("mine forty")
  comment("why forty?")

  now = false -- it was not told
  hand_over()
  eq(store.read(id, "told"), {})
  now = true
  hand_over()
  local told = store.read(id, "told")
  local states = vim.fn.stdpath("state") .. "/better-review.nvim/states"
  eq({ vim.fn.getfperm(states), vim.fn.readdir(states) }, { "rwx------", { told.tree } })

  -- Commits some of it, with what the user had not committed, and leaves the rest
  write(dir .. "/a.lua", numbered(60, { [10] = "mine ten", [40] = "fixed forty" }))
  commit(dir, "a fix")
  write(dir .. "/new.lua", "from the agent\n")
  os.remove(dir .. "/gone.lua")
  local before = objects()
  keys("c")
  refresh() -- not while something is written
  vim.wait(300)
  keys("<Esc>")
  if vim.api.nvim_win_get_config(0).relative ~= "" then keys("q") end
  assert(not has("fixed forty"))
  messages = {}
  refresh()
  wait("new", function() return has("fixed forty") end)
  eq({ has("from the agent"), has("not committed"), has("mine ten") }, { true, false, false })
  assert(said("Only what changed since"))
  local list = list_text()
  assert(list:find("gone.lua", 1, true) and not list:find("mine.lua", 1, true), list)
  wait("the comment, on the line it was about", function()
    return vim.iter(vim.api.nvim_list_wins()):any(function(win)
      return vim.api.nvim_win_call(win, function() return has("why forty?") end)
    end)
  end)
  local box = vim.api.nvim_buf_get_lines(vim.fn.bufnr("review://commits/"), 0, -1, false)
  eq({ #box, box[1]:find("✓ new  since you told", 1, true) ~= nil, box[2]:find("not committed", 1, true) ~= nil, box[3]:find("first step", 1, true) ~= nil }, { 3, true, true, true })

  -- A later nvim: the folder with the loose objects is another one then. The user's choice to see all is kept.
  keys("q")
  vim.cmd("Review local")
  wait("new again", function() return has("fixed forty") and not has("mine ten") end)
  keys("[g")
  keys("[g")
  keys("[g")
  wait("all", function() return has("mine ten") and has("fixed forty") end)
  write(dir .. "/new.lua", "from the agent\nand more\n")
  refresh()
  wait("still all", function() return has("and more") and has("mine ten") end)

  -- Told again: from there on
  vim.fn.search("and more")
  comment("one more")
  hand_over()
  write(dir .. "/new.lua", "from the agent\nand more\nand last\n")
  refresh()
  wait("newer", function() return has("and last") and not has("fixed forty") end)
  eq(objects(), before)

  -- Its state is gone
  keys("q")
  vim.fs.rm(states, { recursive = true })
  local folder = store.read(id, "told").tree
  store.write(id, "told", vim.tbl_extend("force", store.read(id, "told"), { tree = ("1"):rep(#folder) }))
  messages = {}
  vim.cmd("Review local")
  wait("all of it", function() return has("mine ten") and has("and last") end)
  assert(said("is gone"))
  eq(store.read(id, "told"), {})
  keys("q")
  agents.tell = tell
  vim.cmd.cd(repo)
end)

test("comments that are only here: answers of agents, resolving, and what goes to GitLab", function()
  local drafts = require("better-review.drafts")
  local id = "agents/x!1"
  local place = { path = "a.lua", side = "new", line = 1, from = 1, text = "x", at = "2020-01-01T00:00:00Z" }
  drafts.save(id, vim.tbl_extend("force", place, { id = "d1", body = "one" })) -- like those written before there were answers
  drafts.save(id, vim.tbl_extend("force", place, { id = "d2", body = "two" }))
  drafts.save(id, { id = "d3", body = "to Ann", at = place.at, reply_to = "t1" })
  local function answer(which, text)
    return vim.system({ vim.v.progpath, "--clean", "--headless", "-l", root .. "/answer.lua", drafts.file(id), which }, { stdin = text })
  end
  -- Several at the same time, while this nvim writes too
  local running = {}
  for i = 1, 6 do
    running[i] = answer("d1", "answer " .. i .. "\nit's `done`")
    drafts.save(id, { id = "own" .. i, reply_to = "d1", body = "own " .. i, at = place.at })
  end
  for _, process in ipairs(running) do
    eq(process:wait().code, 0)
  end
  eq(answer("d3", "for Ann's"):wait().code, 0)
  eq(#drafts.all(id), 16)
  eq({ answer("gone", "x"):wait().code, answer("d1", " \n"):wait().code, #drafts.all(id) }, { 1, 1, 16 })

  local files = { { path = "a.lua", new_lines = { "x" }, old_lines = {} } }
  local ann = { id = "t1", notes = { { author = "Ann", body = "why?", at = "" } }, resolvable = true }
  local threads = drafts.merge({ ann }, drafts.all(id), files)
  eq(vim.tbl_map(function(t) return { t.id, #t.notes, t.here } end, threads), { { "t1", 3 }, { "d1", 13, true }, { "d2", 1, true } })
  eq({ threads[1].notes[3].author, threads[1].notes[3].draft }, { "Claude" })

  drafts.resolve(id, "d2", true)
  eq(drafts.merge({}, drafts.all(id), files)[2].resolved, true)
  local open = drafts.open(id)
  eq({ #open, open[1].body, open[2].body }, { 2, "one\n\nown 1\n\nown 2\n\nown 3\n\nown 4\n\nown 5\n\nown 6", "to Ann" })
  drafts.resolve(id, "d2", false)
  eq(#drafts.open(id), 3)
  drafts.delete(id, { id = "d1" }) -- with all below it
  eq(vim.tbl_map(function(d) return d.id end, drafts.open(id)), { "d2", "d3" })
  eq(#drafts.all(id), 3)
end)

test("Claude sessions: order, prompt, and whose comments", function()
  local agents = require("better-review.agents")
  local list = {
    { pid = 1, cwd = "/x", status = "idle" }, { pid = 2, cwd = "/repo/sub", status = "busy" }, { pid = 3, cwd = "/repo2", status = "idle" },
    { pid = 4, cwd = "/work/mr", status = "busy" }, { pid = 5, cwd = "/repo", status = "idle" },
  }
  agents.sort(list, { "/work/mr", "/repo" })
  eq(vim.tbl_map(function(s) return s.pid end, list), { 4, 5, 2, 1, 3 })
  local rule = ("─"):rep(20)
  eq(agents.prompt("❯ old\n" .. rule .. " name ─\n❯\194\160hello\n" .. rule .. "\n  bar"), "hello")
  eq(agents.prompt("❯ old\n" .. rule .. "\n Allow?\n ❯ 1. Yes\n   2. No"), nil)
  eq({ agents.is_mine({ edit = "x", body = "mine" }), agents.is_mine({ edit = "x", body = "CLAUDE: done" }), agents.is_mine({ body = "Ann's" }) }, { true, false, false })
end)

test("S tells an agent, and its answers show up", function()
  local drafts, id = require("better-review.drafts"), "gitlab.example.com/acme/web/shop!5"
  local log = temp .. "/rex.log"
  local function sent()
    return vim.uv.fs_stat(log) and table.concat(vim.fn.readfile(log), "\n") or ""
  end
  local function claude(status)
    write(temp .. "/bin/claude", ("#!/bin/sh\necho '%s'\n"):format(vim.json.encode({
      { pid = 42, kind = "interactive", name = "helper", cwd = repo, status = status }, { kind = "background", name = "bg", state = "blocked" },
    })), true)
  end
  -- The screen has a prompt with what was typed into it
  local function rex(typed)
    write(temp .. "/bin/rex", ([[#!/bin/sh
case "$1" in
  ls) echo '{"sessions":[{"session_id":"s1"},{"session_id":"s2"}]}';;
  block) case "$*" in *s2*) echo '{"foreground":{"pid":42}}';; *) exit 1;; esac;;
  capture) printf '%%s\n' '────────'; if [ -f %s ]; then echo "❯ %s$(cut -c1-30 %s)"; else echo '❯ '; fi;;
  send) printf '%%s' "$2" | tr -d '\033' | sed 's/\[20[01]~//g' > %s;;
  send-key) echo "$@" > %s;;
esac
]]):format(temp .. "/typed", typed, temp .. "/typed", temp .. "/typed", log), true)
  end
  write(temp .. "/bin/ps", "#!/bin/sh\necho 'claude HOME=/x REX_BLOCK=block:b-1 A=b'\n", true)
  claude("idle")
  rex("")
  local glab = io.open(temp .. "/bin/glab"):read("*a")
  write(temp .. "/bin/glab", (glab:gsub("echo '{}'", [[echo '{"id":"new1"}']])), true)
  write(temp .. "/discussions.json", vim.json.encode({ { id = "t1", notes = {
    { id = 1, author = { name = "Me", id = 7 }, created_at = "2020-01-01T00:00:00Z", body = "posted before", system = false, resolved = false, resolvable = true },
    { id = 2, author = { name = "Me", id = 7 }, created_at = "2020-01-01T00:00:00Z", body = "CLAUDE: did it", system = false },
  } } }))
  open("5")
  local function has(text) return vim.fn.search("\\V" .. text, "nw") > 0 end
  wait("comments", function() return has("posted before") end)
  keys("R")
  keys("gg/^line 50 changed<CR>c")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "please rename" })
  keys("<CR>")

  local ui_select, choices, sessions = vim.ui.select, nil, nil
  local function choose(what)
    os.remove(log)
    os.remove(temp .. "/typed")
    messages, sessions = {}, nil
    vim.ui.select = function(items, opts, cb)
      local texts = vim.tbl_map(opts.format_item, items)
      if items[1].pid then
        sessions = texts
        return cb(items[1])
      end
      choices = texts
      cb(items[vim.fn.index(texts, what) + 1])
    end
    keys("S")
  end
  local function told()
    return table.concat(vim.fn.readfile((assert(io.open(temp .. "/typed")):read("*a"):match("^Read (.+) and do what it says%.$"))), "\n")
  end
  local before = #posts()
  choose("Keep them here, tell an agent")
  wait("told", function() return said("helper has your comments") end)
  eq(choices, { "Keep them here, tell an agent", "Post them to GitLab, tell an agent", "Post them to GitLab", "Tell an agent about your 1 open comment on GitLab", "Approve (not reviewed yet)", "Merge", "Make it a draft", "Tell an agent to rebase (no conflicts)", "Chapterize", "Close without merging", "Delete them" })
  eq(#sessions, 2) -- and a new one
  assert(sessions[1]:find("idle", 1, true) and sessions[1]:find("helper", 1, true), sessions[1])
  eq(sent(), "send-key enter -s s2 -b block:b-1")
  local text, draft = told(), drafts.all(id)[1]
  for _, part in ipairs({ "src/cart.lua:5", "Code: `line 50 changed`", "please rename", draft.id, "answer.lua", "Never resolve" }) do
    assert(text:find(part, 1, true), part .. "\n" .. text)
  end
  assert(not text:find("posted before", 1, true) and not text:find("glab", 1, true), text)
  eq(#posts(), before)

  -- Its answer comes up by itself, c below it answers, x resolves
  assert(drafts.answer(drafts.file(id), draft.id, "renamed it"))
  wait("the answer", function() return has("renamed it") end)
  keys("gg/renamed it<CR>d")
  assert(said("Go to a comment of yours"))
  keys("c")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "not there" })
  keys("<CR>")
  assert(has("not there"))
  keys("gg/renamed it<CR>x")
  assert(line():find("✓ You, not sent: please rename", 1, true), line())
  eq(#drafts.open(id), 0)
  keys("x")
  eq(#drafts.open(id), 1)

  -- Nothing is typed where it could answer a question
  claude("waiting")
  choose("Keep them here, tell an agent")
  wait("not idle", function() return said("not waiting for a message") end)
  eq({ sent(), vim.fn.filereadable(temp .. "/typed") }, { "", 0 })
  claude("busy") -- it works, and may still have something typed in its prompt
  rex("a draft ")
  choose("Keep them here, tell an agent")
  wait("not sent", function() return said("something else is typed in there") end)
  eq(sent(), "")
  rex("")
  eq(#drafts.open(id), 1)

  local agents = require("better-review.agents")
  local can_tell = agents.can_tell
  agents.can_tell = function() return false end
  choose("nothing")
  eq(choices, { "Post them to GitLab", "Approve (not reviewed yet)", "Merge", "Make it a draft", "Chapterize", "Close without merging", "Delete them" })
  agents.can_tell = can_tell

  -- The session that made it is first and says so, also if it runs again since then. If it is closed, the title says it
  local good = io.open(temp .. "/bin/claude"):read("*a")
  write(temp .. "/bin/claude", ("#!/bin/sh\necho '%s'\n"):format(vim.json.encode({
    { pid = 1, kind = "interactive", name = "a", cwd = repo, status = "idle" }, { pid = 2, kind = "interactive", name = "maker", cwd = "/x", status = "busy" },
  })), true)
  local function offered(maker)
    local got
    vim.ui.select = function(items, opts) got = { opts.prompt, unpack(vim.tbl_map(opts.format_item, items)) } end
    agents.tell(repo, repo, "", nil, maker, "merge request")
    wait("sessions", function() return got end)
    return got
  end
  local short = vim.fn.fnamemodify(repo, ":~")
  local new_one = "+ New Claude session in a new tab"
  for _, maker in ipairs({ { pid = 2, name = "old name" }, { pid = 99, name = "maker" }, { name = "maker" } }) do
    eq(offered(maker), { "Which Claude session?", "○ busy     maker  ★ made this  /x", "● idle     a                   " .. short, new_one })
  end
  eq(offered({ name = "gone" }), { "Which Claude session? gone made this merge request, but is closed", "● idle     a      " .. short, "○ busy     maker  /x", new_one })
  eq(offered(nil), { "Which Claude session?", "● idle     a      " .. short, "○ busy     maker  /x", new_one })

  -- The last one is a new session, also if none is running: it starts in the folder, with the comments, and its tab is shown
  write(temp .. "/bin/claude", "#!/bin/sh\necho '[]'\n", true)
  local rex_before = io.open(temp .. "/bin/rex"):read("*a")
  write(temp .. "/bin/rex", ([[#!/bin/sh
case "$*" in
  *new_tab.lua*) echo "$@" >> %s; printf 'session:1\twindow:new\n';;
  "client ls --json") echo '{"clients":[{"client_id":"c1","info":{"kind":"app"}}]}';;
  *) echo "$@" >> %s;;
esac
]]):format(log, log), true)
  eq(offered(nil), { "Which Claude session? No Claude session is running", new_one })
  local config, done_with = vim.env.CLAUDE_CONFIG_DIR, 0
  vim.env.CLAUDE_CONFIG_DIR = nil
  vim.ui.select = function(items, _, cb) cb(items[#items]) end
  for _, case in ipairs({ { nil, nil, "claude" }, { "/my work", nil, "CLAUDE_CONFIG_DIR='/my work' claude" }, { "/my work", "my-claude", "my-claude" } }) do
    os.remove(log)
    messages = {}
    vim.g.review_claude_config, vim.g.review_claude_command = case[1], case[2]
    agents.tell(repo, repo, "the comments", function() done_with = done_with + 1 end)
    wait("a new session", function() return said("A new Claude session has your comments") end)
    local lines = vim.fn.readfile(log)
    local path = lines[1]:match("^do /.*/rex/new_tab.lua cwd=" .. vim.pesc(repo .. " input=" .. case[3]) .. " 'Read (.+) and do what it says%.'$")
    eq({ vim.fn.readfile(assert(path, lines[1])), lines[2] }, { { "the comments" }, "-C c1 do session.select session_id=session:1 window_id=window:new" })
  end
  eq(done_with, 3)
  local is_new
  agents.tell(repo, repo, "x", function(new) is_new = new end, nil, "merge request", "the rebase of !5")
  wait("a rebase", function() return said("A new Claude session has the rebase of !5") end)
  eq(is_new, true)
  write(temp .. "/bin/rex", "#!/bin/sh\necho 'no Rex here' >&2; exit 1\n", true)
  agents.tell(repo, repo, "the comments", function() done_with = done_with + 1 end)
  wait("the error", function() return said("A new Claude session was not told: ") end)
  eq(done_with, 3)
  vim.g.review_claude_config, vim.g.review_claude_command, vim.env.CLAUDE_CONFIG_DIR = nil, nil, config
  write(temp .. "/bin/rex", rex_before, true)
  write(temp .. "/bin/claude", good, true)

  choose("Post them to GitLab, tell an agent")
  wait("told", function() return said("helper has your comments") end)
  eq(posts()[before + 1].body, "please rename\n\nnot there") -- not what the agent wrote
  text = told()
  for _, part in ipairs({ "ID: `new1`", "glab api", "discussions/ID/notes", "CLAUDE: Your answer", "please rename" }) do
    assert(text:find(part, 1, true), part .. "\n" .. text)
  end
  assert(not text:find("posted before", 1, true) and not text:find("answer.lua", 1, true), text)
  eq(#drafts.all(id), 0)

  choose("Tell an agent about your 1 open comment on GitLab")
  wait("told", function() return said("helper has your comments") end)
  text = told()
  assert(text:find("ID: `t1`", 1, true) and text:find("\nposted before", 1, true) and text:find("> Me: CLAUDE: did it", 1, true), text)

  vim.ui.select = ui_select
  write(temp .. "/bin/glab", glab, true)
  for _, name in ipairs({ "claude", "rex", "ps" }) do
    os.remove(temp .. "/bin/" .. name)
  end
  write(temp .. "/discussions.json", "[]")
  open("5")
  wait("no comments", function() return not has("posted before") end)
  keys("gg")
end)

test("a asks Claude in a chat, which goes on with what was said", function()
  open("5")
  vim.wait(300) -- it was open already, and looks for the folder again
  local store, chat = require("better-review.store"), require("better-review.chat")
  local win = vim.api.nvim_get_current_win()
  local _, view = debug.getupvalue(vim.fn.maparg("gd", "n", false, true).callback, 2)
  local id = view.review.id
  local function claude(script)
    write(temp .. "/bin/claude", ("#!/bin/sh\necho \"$@\" > %s/ask.args; cat > %s/ask.in\n"):format(temp, temp) .. script, true)
  end
  local function answers(text, session)
    claude(("cat <<'EOF'\n%s\nEOF\n"):format(vim.json.encode({ type = "result", result = text, session_id = session or "s1" })))
  end
  local function shown() return table.concat(vim.api.nvim_buf_get_lines(view.buf.chat, 0, -1, false), "\n") end
  local function ask(press, text)
    keys(press)
    eq(vim.api.nvim_get_current_win(), view.win.ask)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
    keys("<CR>")
    wait("question", function() return shown():find(text, 1, true) end)
  end
  local function prompt() return table.concat(vim.fn.readfile(temp .. "/ask.in"), "\n") end
  local function args() return vim.fn.readfile(temp .. "/ask.args")[1] end
  wait("folder", function() return list_text():find("folder: ready", 1, true) or list_text():find("another commit", 1, true) end)

  answers("It is **a line**, see `cart.lua:12` and nope.lua:3, at 14:02")
  ask("gg/^line 50 changed<CR>Vja", "what is it?")
  eq(vim.api.nvim_get_current_win(), win) -- on with the review
  assert(shown():find("You · src/cart.lua:5", 1, true), shown())
  wait("answer", function() return shown():find("It is a line", 1, true) end)
  for _, part in ipairs({ "My question is about src/cart.lua:5", "```\nline 50 changed\n", "what is it?", "Changes of src/cart.lua", "Changes of src/added.lua", "+line 50 changed\n" }) do
    assert(prompt():find(part, 1, true), part .. "\n" .. prompt())
  end
  assert(args():find("--tools Read,Grep,Glob ", 1, true) and args():find("--safe-mode", 1, true) and args():find("--restricted", 1, true) and not args():find("--resume", 1, true), args())

  -- Opening it does not leave the code scrolled sideways
  keys("\\i")
  keys("gg/^line 50 changed<CR>$")
  local columns = vim.o.columns
  vim.o.columns = 200
  keys("\\i")
  vim.cmd("redraw")
  eq(vim.fn.winsaveview().leftcol, 0)
  vim.o.columns = columns

  -- Like in Claude Code: the end is right above the box, and what is short starts further down
  local function on_top() return vim.api.nvim_win_call(view.win.chat, function() return vim.fn.line("w0") end) end
  local function at_the_end()
    return vim.api.nvim_win_call(view.win.chat, function() return vim.fn.line("w$") == vim.fn.line("$") end)
  end
  local height = vim.fn.getwininfo(view.win.chat)[1].height
  local lines = view.chat_lines
  local function show(count)
    view.chat_lines = function()
      local rows = {}
      for i = 1, count do rows[i] = { text = "row " .. i, marks = {} } end
      return rows
    end
    view:render_chat()
    view:end_of_chat()
  end
  show(2)
  eq({ vim.fn.getbufline(view.buf.chat, height - 1)[1], on_top(), at_the_end() }, { "row 1", 1, true })
  show(height + 5)
  eq({ on_top(), at_the_end() }, { 6, true })
  vim.api.nvim_set_current_win(view.win.chat) -- reading in there: the text stays where it is
  keys("gg")
  show(height + 9)
  eq(on_top(), 1)
  eq(vim.wo[view.win.chat].cursorline, true)
  vim.api.nvim_set_current_win(win)
  eq({ vim.wo[view.win.chat].cursorline, vim.wo[win].cursorline }, { false, true })
  view.chat_lines = lines
  view:render_chat()
  view:end_of_chat()

  -- The next one goes on, and does not say again what Claude knows
  answers("Second")
  ask("gg/^line 50 changed<CR>Va", "and this?")
  wait("answer", function() return shown():find("Second", 1, true) end)
  assert(args():find("--resume s1", 1, true) and args():find("--restricted", 1, true), args())
  assert(prompt():find("^My question is about src/cart.lua:5") and not prompt():find("Changes of ", 1, true) and not prompt():find("I am reviewing", 1, true), prompt())

  -- Enter goes to the place in the answer, or to what the question is about
  local function enter(text, col)
    vim.api.nvim_set_current_win(view.win.chat)
    vim.fn.cursor(1, 1)
    assert(vim.fn.search("\\V" .. text) > 0, text)
    if col then
      vim.fn.search("\\V" .. col)
    end
    keys("<CR>")
  end
  enter("It is a line", "cart.lua")
  eq({ vim.api.nvim_get_current_win(), line() }, { win, "line ten, again" })
  enter("You · src/cart.lua:5")
  eq({ vim.api.nvim_get_current_win(), line() }, { win, "line 50 changed" })
  vim.api.nvim_set_current_win(view.win.chat)
  local marks = view.review.files
  keys("r") -- not a key in here: it would mark the file
  eq(view.review.files, marks)
  answers("Third")
  ask("a", "go on")
  eq(vim.api.nvim_get_current_win(), view.win.chat)
  wait("answer", function() return shown():find("Third", 1, true) end)
  assert(prompt():find("^My question:\n\ngo on"), prompt())
  vim.api.nvim_set_current_win(win)

  -- Two at once: one after the other. Closed, it says that there is an answer
  claude("sleep 0.3; echo '" .. vim.json.encode({ type = "result", result = "Slow", session_id = "s1" }) .. "'\n")
  ask("gg/^line 50 changed<CR>a", "is it safe?")
  ask("gg/^line 50 changed<CR>a", "really?")
  assert(shown():find("Thinking · 0s", 1, true) and shown():find("waits for the one before", 1, true) and select(2, shown():gsub("You\n", "")) == 3, shown())
  messages = {}
  keys("\\i")
  eq({ view.win.chat, view.chat }, { nil, false })
  wait("both", function() return #vim.tbl_filter(function(one) return one.answer == "Slow" end, chat.of(id).questions) == 2 end)
  assert(said("Answer ready: is it safe? · \\i shows it"), vim.inspect(messages))
  keys("\\i")
  assert(view.win.chat and shown():find("Slow", 1, true), shown())

  -- What Claude does right now, and the answer as it is written; what was said before a look at a file is not part of it
  local function event(one) return vim.json.encode({ type = "stream_event", event = one }) end
  local function text(piece) return event({ type = "content_block_delta", delta = { type = "text_delta", text = piece } }) end
  local start = event({ type = "message_start" })
  local read = vim.json.encode({ type = "assistant", message = { content = { { type = "tool_use", name = "Read", input = { file_path = vim.uv.fs_realpath(view.review.folder.path) .. "/src/cart.lua" } } } } })
  claude(("cat <<'EOF'\n%s\n%s\n%s\nEOF\nsleep 0.5\ncat <<'EOF'\n%s\n%s\nEOF\nsleep 0.5\ncat <<'EOF'\n%s\n%s\nEOF\n"):format(
    start, text("Let me look."), read, start, text("It **ad"), text("ds** up"), vim.json.encode({ type = "result", result = "It **adds** up", session_id = "s1" })))
  ask("gg/^line 50 changed<CR>a", "live?")
  wait("step", function() return shown():find("Reading src/cart.lua · 0s", 1, true) end)
  wait("piece", function() return shown():find("Writing · 0s", 1, true) end)
  assert(shown():find("It **ad\n", 1, true) and not shown():find("Let me look", 1, true) and at_the_end(), shown())
  vim.api.nvim_win_call(view.win.chat, function() vim.cmd("normal! ggzt") end)
  local ticks = shown()
  wait("tick", function() return shown() ~= ticks end)
  eq(vim.fn.getwininfo(view.win.chat)[1].topline, 1) -- scrolled up to read: it stays there
  wait("answer", function() return shown():find("It adds up", 1, true) end)
  assert(not shown():find("Writing", 1, true), shown())
  eq(chat.of(id).timer, nil)

  -- The code map takes its place, and the other way round
  view:show_right("map")
  eq({ view.win.chat, view.win.map ~= nil }, { nil, true })
  keys("\\i")
  eq({ view.win.map, view.win.chat ~= nil }, { nil, true })
  for _, layout in ipairs({ "\\s", "\\s" }) do
    keys(layout)
    assert(vim.api.nvim_win_is_valid(view.win.chat))
  end

  -- New commits: a line in the chat, and Claude hears of it
  local mr_head = view.review.mr.head
  view.review.mr.head = "newer"
  view:render_chat()
  assert(shown():find("the code has changed", 1, true), shown())
  answers("Fourth")
  ask("gg/^line 50 changed<CR>Va", "still?")
  wait("answer", function() return shown():find("Fourth", 1, true) end)
  assert(prompt():find("The code has changed since my last question", 1, true) and prompt():find("Changes of src/cart.lua", 1, true), prompt())
  view.review.mr.head = mr_head

  -- S gives an answer to an agent, with what was said before: in the chat the one of the cursor, in the code the last one
  local agents, select, input = require("better-review.agents"), vim.ui.select, vim.ui.input
  local tell, can_tell, told, offered = agents.tell, agents.can_tell, nil, nil
  agents.can_tell = function() return true end
  agents.tell = function(_, _, text, _, _, _, task) told = { text, task } end
  vim.ui.select = function(items, _, cb)
    offered = vim.tbl_map(function(item) return item[1] end, items)
    cb(vim.iter(items):find(function(item) return vim.startswith(item[1], "Tell an agent to fix it") end))
  end
  local function fix(at, extra)
    told, offered = nil, nil
    vim.ui.input = function(_, cb) cb(extra) end
    if at then
      vim.api.nvim_set_current_win(view.win.chat)
      vim.fn.cursor(1, 1)
      assert(vim.fn.search("\\V" .. at) > 0, at)
    end
    keys("S")
    wait("menu", function() return offered end)
  end
  fix("Third", nil)
  eq({ offered[1], told }, { "Tell an agent to fix it: go on" })
  fix("Second", "keep it short")
  eq({ offered[1], told[2] }, { "Tell an agent to fix it: and this?", "the answer to fix" })
  for _, part in ipairs({ "and this?", "> Second", "## What I want\n\nkeep it short", "push it to the branch", "merge_requests/5", "only as context\n\nMy question about src/cart.lua:5", "> It is **a line**" }) do
    assert(told[1]:find(part, 1, true), part .. "\n" .. told[1])
  end
  assert(not told[1]:find("Third", 1, true), told[1])
  fix("It is a line", "")
  assert(told[1]:find("what is it?", 1, true) and not told[1]:find("What I want", 1, true) and not told[1]:find("as context", 1, true), told[1])
  vim.api.nvim_set_current_win(win)
  fix(nil, "")
  assert(told[1]:find("still?\n\nIts answer:\n\n> Fourth", 1, true), told[1])
  keys("\\i")
  fix(nil, "")
  eq(told, nil) -- the chat is closed: not offered
  keys("\\i")
  agents.tell, agents.can_tell, vim.ui.select, vim.ui.input = tell, can_tell, select, input

  -- The session is gone: a new one hears what was said
  claude([[case "$*" in *--resume*) echo "No conversation found with session ID: s1" >&2; exit 1;; esac
echo ']] .. vim.json.encode({ type = "result", result = "Fifth", session_id = "s2" }) .. "'\n")
  ask("gg/^line 50 changed<CR>Va", "again?")
  wait("answer", function() return shown():find("Fifth", 1, true) end)
  assert(prompt():find("This is what we said before", 1, true) and prompt():find("Fourth", 1, true) and prompt():find("again?", 1, true), prompt())
  eq(store.read(id, "chat").session, "s2")
  claude("echo 'no credit' >&2; exit 1\n")
  ask("gg/^line 50 changed<CR>Va", "broken?")
  wait("error", function() return shown():find("No answer: no credit", 1, true) end)
  eq(store.read(id, "chat").session, "s2") -- the next question still knows all

  -- S starts a new one, and stops the question that is being asked
  claude(("echo $$ > %s/ask.pid; exec sleep 30\n"):format(temp))
  ask("gg/^line 50 changed<CR>Va", "too long?")
  wait("started", function() return vim.uv.fs_stat(temp .. "/ask.pid") end)
  local pid = tonumber(vim.fn.readfile(temp .. "/ask.pid")[1])
  local ui_select, confirm = vim.ui.select, vim.fn.confirm
  vim.ui.select = function(items, _, cb)
    cb(vim.iter(items):find(function(item) return vim.startswith(item[1], "New chat") end))
  end
  vim.fn.confirm = function() return 1 end
  keys("S")
  vim.ui.select, vim.fn.confirm = ui_select, confirm
  wait("stopped", function() return vim.uv.kill(pid, 0) ~= 0 end)
  assert(shown():find("No questions yet", 1, true), shown())
  eq({ #chat.of(id).questions, store.read(id, "chat") }, { 0, {} })

  -- On the name of a file, and on a comment
  answers("All fine")
  vim.fn.cursor(vim.fn.line("$"), 1)
  vim.fn.search("src/cart.lua.*\\[M\\]", "bw")
  keys("a")
  eq({ view.asks_about, vim.api.nvim_get_current_win() }, { "src/cart.lua", view.win.ask })
  keys("<Esc>")
  eq(vim.api.nvim_get_current_win(), win)
  keys("gg/^line 50 changed<CR>a")
  eq(view.asks_about, nil)
  keys("q")
  vim.api.nvim_set_current_win(view.win.files)
  vim.fn.search("cart.lua", "w")
  keys("a")
  eq(view.asks_about, "src/cart.lua")
  -- Vim's keys work, and the text stays: `a` goes on with it, with other lines selected it is about those
  keys("ihalf a question<Esc>0dw")
  eq(view:typed(), "a question")
  keys("q")
  eq(vim.api.nvim_get_current_win(), view.win.files)
  vim.api.nvim_set_current_win(win)
  keys("gg/^line 50 changed<CR>a")
  eq({ view:typed(), view.asks_about }, { "a question", "src/cart.lua" })
  keys("<Esc>Va")
  eq({ view:typed(), view.asks_about }, { "a question", "src/cart.lua:52" })
  keys("\\i") -- closing the chat keeps it too
  eq({ view.win.ask, vim.api.nvim_get_current_win(), view:typed() }, { nil, win, "a question" })
  vim.fn.cursor(vim.fn.line("$"), 1)
  vim.fn.search("src/cart.lua.*\\[M\\]", "bw")
  ask("a", "and this one?")
  wait("answer", function() return shown():find("All fine", 1, true) end)
  assert(prompt():find("My question is about the file src/cart.lua.", 1, true), prompt())
  view.commented = function()
    vim.cmd("normal! \27")
    return { thread = { path = "src/cart.lua", side = "new", line = 52, notes = { { author = "Ann", body = "is this fast?" }, { author = "Bob", body = "no" } } } }
  end
  answers("It is slow")
  ask("Va", "who is right?")
  view.commented = nil
  wait("answer", function() return shown():find("It is slow", 1, true) end)
  eq(prompt(), "My question is about the comment on src/cart.lua:52:\n\nAnn: is this fast?\n\nBob: no\n\nMy question:\n\nwho is right?")
  chat.clear(id)
  view.review:watch_chat()
  -- What is too long is only named
  local long = { path = "long.lua", old_path = "long.lua", old_lines = {}, new_lines = { ("x"):rep(200001) } }
  local small = { path = "b.lua", old_path = "a.lua", old_lines = { "1" }, new_lines = { "2" } }
  local other = chat.of("other")
  chat.ask(other, { text = "why?" }, { folder = temp, title = "T", files = { long, small, { path = "p.png", binary = true } }, description = "About carts" })
  wait("answer", function() return other.questions[1].answer end)
  assert(prompt():find("Its description:\n\nAbout carts", 1, true) and prompt():find("Changes of b.lua (before: a.lua)", 1, true), #prompt())
  assert(prompt():find("not shown here:\n\n- long.lua\n- p.png\n", 1, true) and #prompt() < 2000, #prompt())
  chat.clear("other")
  os.remove(temp .. "/bin/claude")
  keys("\\i")
  eq(view.win.chat, nil)
  keys("gg")
end)

test("chapters: Claude sorts the files and names suspicious spots, and none gets lost", function()
  local chapters = require("better-review.chapters")
  local function has(text)
    return vim.iter(vim.api.nvim_buf_get_lines(vim.fn.bufnr("%"), 0, -1, false)):any(function(line) return line:find(text, 1, true) ~= nil end)
  end
  open("5")
  wait("folder", function() return list_text():find("folder: ready", 1, true) or list_text():find("another commit", 1, true) end)
  local win = vim.api.nvim_get_current_win()
  local before = list_text()
  local answer = {
    story = "The cart counts better.",
    chapters = {
      { title = "The cart", why = "It counts lines.", skim = false, files = { "src/cart.lua", "src/cart.lua", "nope.lua" } },
      { title = "Nothing", why = "Only wrong names.", skim = false, files = { "nope.lua" } },
    },
    spots = {
      { file = "src/cart.lua", line = 7, code = "  line 50 changed", title = "a wrong count", why = "It may count twice." },
      { file = "src/cart.lua", line = 1, code = "not there", title = "made up", why = "No such line." },
      { file = "nope.lua", line = 1, code = "x", title = "made up", why = "No such file." },
    },
  }
  local function claude(result)
    write(temp .. "/claude.json", vim.json.encode(result))
    write(temp .. "/bin/claude", ("#!/bin/sh\necho \"$@\" > %s/ask.args; cat > %s/ask.in; cat %s/claude.json\n"):format(temp, temp, temp), true)
  end
  claude({ is_error = true, result = "no credit" })
  messages = {}
  keys("\\p")
  wait("error", function() return said("No chapters: no credit") end)
  eq(list_text(), before)
  claude({ structured_output = answer })
  vim.g.review_claude_model, vim.g.review_claude_effort = "sonnet", "low"
  keys("\\p")
  wait("chapters", function() return list_text():find("1 The cart  0/1", 1, true) end)
  local args = vim.fn.readfile(temp .. "/ask.args")[1]
  assert(args:find("--model sonnet", 1, true) and args:find("--effort low", 1, true) and args:find("--json-schema", 1, true), args)
  local list = list_text()
  assert(list:find("The cart counts better.", 1, true) and list:find("! maybe: a wrong count", 1, true) and list:find("2 Not sorted  0/", 1, true), list)
  assert(not list:find("Nothing", 1, true), list)
  assert(has("1 The cart") and has("It counts lines."))
  -- The spot is found by its code, the number was wrong
  keys("gg]w")
  eq(vim.api.nvim_get_current_line(), "line 50 changed")
  keys("<CR>")
  assert(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("It may count twice.", 1, true))
  keys("q")
  eq(vim.api.nvim_get_current_win(), win)
  -- r on a chapter marks its files
  vim.api.nvim_set_current_win(vim.fn.bufwinid("review://files/"))
  vim.fn.search("1 The cart")
  keys("r")
  assert(list_text():find("1 The cart  ✓", 1, true), list_text())
  vim.fn.search("1 The cart", "b")
  keys("r<CR>")
  assert(list_text():find("▶ 1 The cart  0/1 !", 1, true), list_text())
  keys("<CR>")
  vim.api.nvim_set_current_win(win)
  -- Another model: it asks. Else it only switches
  vim.g.review_claude_model = nil
  local ui_select, prompt = vim.ui.select, nil
  vim.ui.select = function(items, opts, cb) prompt = opts.prompt cb(items[1], 1) end
  keys("\\p")
  assert(not list_text():find("The cart  ", 1, true) and not has("It counts lines."), list_text())
  eq(list_text(), before)
  keys("\\p")
  vim.ui.select, vim.g.review_claude_effort = ui_select, nil
  eq(prompt, "Another model or effort is set now")
  assert(list_text():find("1 The cart  0/1", 1, true))
  -- Claude has read other code: the list says so
  assert(not list_text():find("Code changed", 1, true), list_text())
  local saved = require("better-review.store").read("gitlab.example.com/acme/web/shop!5", "chapters")
  eq({ saved.on, type(saved.head) }, { true, "string" })
  local view = vim.iter(vim.api.nvim_buf_get_keymap(0, "n")):find(function(key) return key.lhs == "\\p" end)
  view = select(2, debug.getupvalue(view.callback, 2))
  view.review.chapters.head = "older"
  view.review:show_files(view.files, view.review.shown)
  assert(list_text():find("Code changed since Claude read it", 1, true), list_text())
  -- The chat knows them, also while the folders are shown. It hears of them once, and again when they are others
  local chat = require("better-review.chat").of(view.review.id)
  local function hears(session)
    claude({ type = "result", result = "Sure", session_id = session or "c1" })
    view.review:send_question("explain chapter 1")
    wait("answer", function() return not chat.busy end)
    eq(chat.questions[#chat.questions].answer, "Sure")
    return table.concat(vim.fn.readfile(temp .. "/ask.in"), "\n")
  end
  local heard = hears()
  assert(heard:find("Chapter 1: The cart\nIt counts lines.\n- src/cart.lua\n\nChapter 2: Not sorted\n", 1, true), heard)
  assert(heard:find("- src/cart.lua:52 maybe: a wrong count. It may count twice.", 1, true), heard)
  eq(hears(), "My question:\n\nexplain chapter 1")
  keys("\\p")
  assert(not list_text():find("Code changed", 1, true), list_text())
  local order = vim.tbl_map(function(file) return file.path end, view.review.full)
  eq(hears(), "My question:\n\nexplain chapter 1")
  eq(vim.tbl_map(function(file) return file.path end, view.review.full), order)
  view.review.chapters.chapters[1].title = "Another"
  heard = hears()
  assert(heard:find("Chapter 1: Another", 1, true) and not heard:find("Changes of", 1, true), heard)
  view.review.chapters.chapters[1].title = "The cart"
  require("better-review.chat").clear(view.review.id)
  view.review:watch_chat()
  view:render_chat()
  keys("\\i")
  vim.api.nvim_set_current_win(win)
  os.remove(temp .. "/bin/claude")
  -- Every file is there once, and the old order comes back
  local files = {}
  for _, path in ipairs({ "a", "b", "c", "d" }) do
    table.insert(files, { path = path, hunks = {} })
  end
  local function paths() return table.concat(vim.tbl_map(function(file) return file.path end, files)) end
  local sorted = chapters.sort({ story = "", spots = {}, chapters = { { title = "1", files = { "d", "b" } }, { title = "2", files = { "b", "a" } } } }, files)
  eq({ paths(), #sorted.list, sorted.list[3].title }, { "dbac", 3, "Not sorted" })
  eq({ chapters.sort(nil, files), paths() }, { nil, "abcd" })
  -- As a tree: each folder is there once in a chapter, and is only about the files of that chapter
  files = {}
  for _, path in ipairs({ "src/a/one", "src/b/two", "src/a/three", "src/four" }) do
    table.insert(files, { path = path, hunks = {} })
  end
  vim.g.review_chapters_tree = true
  chapters.sort({ story = "", spots = {}, chapters = { { title = "1", files = { "src/a/three", "src/b/two", "src/a/one" } } } }, files)
  eq(paths(), "src/a/threesrc/a/onesrc/b/twosrc/four")
  view.review.chapters.chapters = { { title = "First", why = "One.", skim = false, files = { "src/cart.lua", "src/added.lua" } } }
  view.review.chapters.on = true
  view.review:show_files(view.files, view.review.shown)
  vim.api.nvim_set_current_win(vim.fn.bufwinid("review://files/"))
  assert(list_text():find("1 First  0/2", 1, true) and list_text():find("2 Not sorted  0/7", 1, true), list_text())
  eq(select(2, list_text():gsub("▼ src/", "")), 2)
  vim.fn.cursor(1, 1)
  vim.fn.search("^   ▼ src/")
  keys("<CR>")
  assert(vim.api.nvim_get_current_line():find("▶ src/", 1, true), vim.api.nvim_get_current_line())
  eq({ select(2, list_text():gsub("▶ src/", "")), select(2, list_text():gsub("▼ src/", "")) }, { 1, 1 }) -- only the one in this chapter
  eq({ #view:folder(), select(2, view:folder()) }, { 2, "in src/" })
  keys("<CR>")
  vim.g.review_chapters_tree = nil
  view.review.chapters.on = false
  view.review:show_files(view.files, view.review.shown)
  vim.api.nvim_set_current_win(win)
  keys("gg")
end)

test("the overview chapterizes several in the background, and says how it goes", function()
  local store, chapters = require("better-review.store"), require("better-review.chapters")
  local id = "gitlab.example.com/acme/web/shop!"
  open("5")
  local win = vim.api.nvim_get_current_win()
  local key = vim.iter(vim.api.nvim_buf_get_keymap(0, "n")):find(function(one) return one.lhs == "\\p" end)
  local _, view = debug.getupvalue(key.callback, 2)
  local before = list_text()
  view.review.chapters = {}
  store.write(id .. "5", "chapters", vim.empty_dict())
  local head = vim.json.decode(table.concat(vim.fn.readfile(temp .. "/mr.json"), "\n")).diff_refs.head_sha
  local list = vim.fn.readfile(temp .. "/list.json", "b")
  local nodes = {}
  for _, iid in ipairs({ "5", "6", "7" }) do
    table.insert(nodes, { iid = iid, title = "T" .. iid, author = { name = "Bo" }, diffHeadSha = head, detailedMergeStatus = "MERGEABLE" })
  end
  write(temp .. "/list.json", vim.json.encode({ data = { p1 = { mergeRequests = { nodes = nodes } } } }))
  local function claude(result)
    write(temp .. "/claude.json", vim.json.encode(result))
    write(temp .. "/bin/claude", ("#!/bin/sh\ncat > /dev/null; ls > %s/claude.ls; sleep 0.3; cat %s/claude.json\n"):format(temp, temp), true)
  end
  local function line_of(iid)
    return vim.iter(vim.api.nvim_buf_get_lines(0, 0, -1, false)):find(function(l) return l:find("!" .. iid .. " ", 1, true) end) or ""
  end
  local ui_select, offered, title = vim.ui.select, nil, nil
  local function menu(press, pick)
    vim.ui.select = function(items, opts, cb)
      offered, title = vim.tbl_map(opts.format_item, items), opts.prompt
      cb(items[pick], pick)
    end
    vim.fn.search("!5 ")
    keys(press)
    vim.ui.select = ui_select
  end
  store.write(id .. "7", "chapters", { chapters = { { title = "x", why = "", files = {} } }, spots = {}, story = "", head = "older" })
  vim.cmd("Review")
  wait("list", function() return line_of(7):find("● old chapters", 1, true) end)
  assert(not line_of(5):find("chapters", 1, true), line_of(5))
  -- It fails: the list says so, and the menu why
  claude({ is_error = true, result = "no credit" })
  messages = {}
  menu("S", 6)
  assert(line_of(5):find("↻ chapters", 1, true), line_of(5))
  wait("failed", function() return line_of(5):find("✗ chapters", 1, true) end)
  assert(said("No chapters for !5: no credit"))
  menu("S")
  eq(offered[6], "Chapterize again (failed: no credit)")
  -- Two of three
  claude({ structured_output = { story = "S", spots = {}, chapters = { { title = "The cart", why = "W", skim = false, files = { "src/cart.lua" } } } } })
  menu("VjS", 1)
  eq({ title, offered }, { "2 selected", { "Chapterize all 2" } })
  eq(vim.fn.mode(), "n")
  wait("both", function() return line_of(5):find("✓ chapters", 1, true) and line_of(6):find("✓ chapters", 1, true) end)
  assert(vim.tbl_contains(vim.fn.readfile(temp .. "/claude.ls"), "src")) -- it had the code
  eq(store.read(id .. "6", "chapters").head, head)
  menu("VjjS")
  eq(offered, { "Chapterize 1, those without new chapters", "Chapterize all 3 again" })
  -- The review that was open has them too
  wait("in the review", function() return list_text():find("1 The cart  0/1", 1, true) end)
  -- From the menu of the review: new ones, also if they are not old
  local overview = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(win)
  open("5")
  claude({ structured_output = { story = "S", spots = {}, chapters = { { title = "Second time", why = "W", skim = false, files = { "src/cart.lua" } } } } })
  local function in_review(pick)
    vim.ui.select = function(items, _, cb)
      offered = vim.tbl_map(function(item) return item[1] end, items)
      cb(pick and vim.iter(items):find(function(item) return vim.startswith(item[1], "Chapterize") end))
    end
    keys("S")
    vim.ui.select = ui_select
  end
  view.review.chapters.head = "older"
  in_review()
  assert(vim.tbl_contains(offered, "Chapterize again (new commits)"), vim.inspect(offered))
  view.review.chapters.head = head
  in_review(true)
  assert(vim.tbl_contains(offered, "Chapterize again"), vim.inspect(offered))
  in_review() -- Claude is at it
  assert(vim.tbl_contains(offered, "Chapterize (Claude is at it)"), vim.inspect(offered))
  wait("new ones", function() return list_text():find("1 Second time  0/1", 1, true) end)
  if vim.api.nvim_win_is_valid(overview) then
    vim.api.nvim_set_current_win(overview)
  end
  -- One that crashed is not read forever
  chapters.set_reading(id .. "7", { pid = 99999999 })
  eq({ chapters.state(id .. "7", head) }, { "failed", "it was stopped" })
  chapters.set_reading(id .. "7", nil)
  eq(chapters.state(id .. "7", head), "old")
  vim.api.nvim_set_current_win(win)
  open("5")
  keys("\\p")
  eq(list_text(), before)
  view.review.chapters = {}
  for _, iid in ipairs({ 5, 6, 7 }) do
    store.write(id .. iid, "chapters", vim.empty_dict())
  end
  vim.fn.writefile(list, temp .. "/list.json", "b")
  os.remove(temp .. "/bin/claude")
  keys("gg")
end)

test("setup: the same settings, but not over what was toggled, and it knows typos", function()
  local store = require("better-review.store")
  local before, command = store.read("settings"), vim.g.review_claude_command
  store.write("settings", nil, { one_file = false })
  local one_file = vim.g.review_one_file
  messages = {}
  require("better-review").setup()
  require("better-review").setup({ claude_command = "my-claude", one_file = "not this", one_fil = true })
  eq({ vim.g.review_claude_command, vim.g.review_one_file, #messages }, { "my-claude", one_file, 1 })
  assert(said("there is no setting `one_fil`"))
  store.write("settings", nil, next(before) and before or vim.empty_dict())
  vim.g.review_claude_command = command
  -- The README has each one that the code reads
  local readme = table.concat(vim.fn.readfile(root .. "/README.md"), "\n")
  messages = {}
  local all = {}
  for _, path in ipairs(vim.fn.glob(root .. "/lua/better-review/*.lua", false, true)) do
    for name in table.concat(vim.fn.readfile(path), "\n"):gmatch("vim%.g%.review_([a-z_]+)") do
      all[name] = { vim.g["review_" .. name] }
      assert(readme:find("`" .. name .. "`", 1, true), name)
    end
  end
  local names = vim.tbl_keys(all)
  assert(#names > 15, #names)
  for _, name in ipairs(names) do
    require("better-review").setup({ [name] = "x" })
    vim.g["review_" .. name] = all[name][1]
  end
  eq(messages, {})
end)

test("keys: the defaults, own ones, turned off, and one that was a default of something else", function()
  local function reopen(own)
    vim.g.review_keys = own
    keys("q")
    open("5")
    wait("open", function() return vim.fn.search("^line 50 changed", "nw") > 0 end)
    keys("gg")
  end
  local function does(lhs, mode)
    return vim.fn.maparg(lhs, mode or "n", false, true).desc
  end
  reopen(nil)
  keys("]f")
  assert(line():find("%[%u%]"), line()) -- the name of a file
  keys("]c[c]u[u")
  eq({ does("}"), does("zo"), does("zf"), does("?"), does("d") }, {})
  eq({ does("za"), does("dd"), does("]t") }, { "close the file to one line / open it", "delete your comment", "next comment" })
  local one_column = vim.g.review_one_column
  keys("\\s")
  eq(vim.g.review_one_column, not one_column)
  keys("\\s")
  keys("g?")
  local shown_menu = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  for _, part in ipairs({ "Mark as reviewed", "Comments", "Next / previous", "Go to", "Show / hide", "]c [c", "resolve comment" }) do
    assert(shown_menu:find(part, 1, true), part .. "\n" .. shown_menu)
  end
  keys("\\s") -- runs in the review
  eq({ vim.g.review_one_column, vim.api.nvim_win_get_config(0).relative, vim.bo.filetype }, { not one_column, "", "review" })
  keys("g?\\s")
  eq(vim.g.review_one_column, one_column)
  keys("g?q") -- closes only the menu
  eq({ vim.api.nvim_win_get_config(0).relative, vim.bo.filetype }, { "", "review" })
  local grouped = {}
  for _, group in ipairs(require("better-review.menu").groups(vim.tbl_map(function(action)
    return { { "n" }, "", nil, "", action }
  end, vim.tbl_keys(require("better-review.menu").names)))) do
    for _, key in ipairs(group.keys) do
      grouped[key[5]] = true
    end
  end
  eq(vim.tbl_count(grouped), vim.tbl_count(require("better-review.menu").names)) -- each key has a place in the menu
  keys("g?g?")
  local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  for _, part in ipairs({ "\n  \\s ", "\n  Ctrl-o ", "\n  Esc Ctrl-o ", "\n  Enter " }) do
    assert(text:find(part, 1, true), part .. text)
  end
  keys("g?")
  eq(vim.api.nvim_win_get_config(0).relative, "")

  -- The menus of which-key, with a stand-in
  local added = {}
  local leader = vim.g.mapleader
  vim.g.mapleader = " "
  local config = { loaded = true, mappings = { { lhs = "gg", mode = "n" }, { lhs = "gs", mode = "n", group = true }, { lhs = "zz", mode = "n" }, { lhs = "]c", mode = "n", buffer = 99999 } } }
  package.loaded["which-key.config"] = config
  package.loaded["which-key"] = {
    add = function(spec)
      for _, one in ipairs(spec) do
        assert(vim.api.nvim_buf_is_valid(one.buffer))
        added[one[1]] = one.group or one.hidden or one.desc or "no name"
      end
    end,
  }
  vim.keymap.set("n", "]zz", "x")
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
  eq({ added["]c"], added["gs"], added["\\s"] or added["<localleader>s"] }, { "change", "Claude session", "side by side / one column" })
  eq({ added["]"], added["g"], added["\\"] }, { "next", "go to", "show / hide" })
  eq({ added["gg"], added["]zz"], added["zz"], added["d"] }, { true, true }) -- z and d have no menu, there is only za and dd
  eq(#config.mappings, 3)
  for lhs, name in pairs(added) do
    assert(name ~= "no name", lhs)
  end
  added = {}
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
  eq(added, {})
  vim.keymap.del("n", "]zz")
  vim.g.mapleader = leader
  package.loaded["which-key"], package.loaded["which-key.config"] = nil, nil

  messages = {}
  reopen({ resolve = { "X", "<leader>x" }, list_comments = false, reviewed = "a", toggle_spaces = "\\s", nonsense = "k" })
  assert(said("there is no nonsense"))
  eq({ does("X"), does("\\x"), does("x"), does("A") }, { "comment is resolved (folds it) / open again", "comment is resolved (folds it) / open again" })
  eq({ does("a"), does("a", "x") }, { "file or folder is reviewed / not reviewed", "ask Claude about the change; on a file's name: about the file; with lines or a comment selected: about those" })
  eq({ does("\\s"), does("\\w") }, { "ignore changes of spaces only / show them" })
  local keymap = require("better-review.keys")
  eq({ keymap.show("resolve"), keymap.show("list_comments"), keymap.show("list_merge"), keymap.show("toggle_spaces") }, { "X", "(no key)", "Ctrl-Shift-m", "\\s" })
  reopen(own_keys)
end)

-- GitHub, with a stand-in for gh ---------------------------------------------------------

local hub = temp .. "/hub"
local function gh_answer(name, data)
  write(temp .. "/gh-" .. name .. ".json", type(data) == "string" and data or vim.json.encode(data))
end
local function pr(fields)
  return vim.tbl_extend("force", {
    id = "PR_5", number = 5, title = "Better cart", body = "About carts", state = "OPEN", isDraft = false, mergeable = "MERGEABLE", mergeStateStatus = "CLEAN",
    baseRefName = "main", baseRefOid = base, headRefOid = head, author = { login = "bo" }, commits = { nodes = { { commit = {} } } },
  }, fields or {})
end
local function gh_pr(fields)
  gh_answer("pr", { data = { repository = { pullRequest = pr(fields) } } })
end
---@param lists table<string, table[]> reviewThreads, comments, reviews
local function gh_threads(lists)
  for _, name in ipairs({ "reviewThreads", "comments", "reviews" }) do
    gh_answer(name, { { data = { viewer = { login = "me" }, repository = { pullRequest = { [name] = { nodes = lists[name] or {} } } } } } })
  end
end
---What was sent to GitHub: { arguments, data }
local function gh_posts()
  return vim.tbl_map(vim.json.decode, vim.fn.filereadable(temp .. "/gh-posts.log") == 1 and vim.fn.readfile(temp .. "/gh-posts.log") or {})
end
local function on_github(name, fn)
  test("GitHub: " .. name, function()
    if vim.fn.isdirectory(hub) == 0 then
      sh(temp, "git", "clone", "-q", repo, hub)
      sh(hub, "git", "fetch", "-q", "origin", "feature")
      sh(hub, "git", "remote", "set-url", "origin", "https://github.com/acme/shop.git")
      write(temp .. "/bin/gh", ([[#!/bin/sh
cd %s
echo "$@" >> gh.log
case "$*" in
  *"--input -"*|*mutation*)
    case "$*" in *"--input -"*) in=$(cat);; *) in='{}';; esac
    printf '{"to":"%%s","data":%%s}\n' "$(echo "$*" | sed -e 's/.*repos\/acme\/shop\///' -e 's/ --input -//' -e 's/.*query=//' -e 's/"//g')" "$in" >> gh-posts.log
    case "$in" in *'"line"'*) if [ -f gh-refuse ]; then cat gh-refuse; echo 'gh: Validation Failed (HTTP 422)' >&2; exit 1; fi;; esac
    case "$in" in *APPROVE*) echo '{"message":"Unprocessable Entity","errors":["Review Can not approve your own pull request"]}'; echo 'gh: x (HTTP 422)' >&2; exit 1;; esac
    echo '{"id":77}';;
  *compare/*) cat gh-compare.json;;
  *pullRequests*) cat gh-list.json;;
  *reviewThreads*) cat gh-reviewThreads.json;;
  *comments*) cat gh-comments.json;;
  *reviews*) cat gh-reviews.json;;
  *) cat gh-pr.json;;
esac
]]):format(temp), true)
      gh_answer("compare", { merge_base_commit = { sha = base } })
      gh_pr()
      gh_threads({})
    end
    vim.cmd.cd(hub)
    os.remove(temp .. "/gh-posts.log")
    os.remove(temp .. "/gh-refuse")
    fake_wt("exit 1\n")
    fn()
  end)
end
local function gh_comment(id, body, fields)
  return vim.tbl_extend("force", { id = "N" .. id, databaseId = id, body = body, createdAt = "2020-01-01T00:00:0" .. id .. "Z", viewerDidAuthor = false,
    author = { login = "ann" }, state = "SUBMITTED", isMinimized = false, originalCommit = { oid = head } }, fields or {})
end
local function gh_thread(id, body, fields, comment)
  return vim.tbl_extend("force", { id = "T" .. id, path = "src/cart.lua", subjectType = "LINE", diffSide = "RIGHT", isResolved = false,
    comments = { nodes = { gh_comment(id, body, comment) } } }, fields)
end
local hub_repo = { host = "github.com", path = "acme/shop", root = hub, remote = "origin" }
---@return any what the callback got: its error, or else the rest
local function result(fn)
  local done, err, value
  fn(function(e, v) done, err, value = true, e, v end)
  wait("answer", function() return done end)
  return err or value
end

on_github("which project is where, and its remote", function()
  local forge = require("better-review.forge")
  eq({ forge(git.repo(hub)).name, forge(git.repo(repo)).name, forge(nil).name, forge({ host = "acme.ghe.com" }).name }, { "GitHub", "GitLab", "GitLab", "GitHub" })
  eq(git.repo(hub).path, "acme/shop")
  sh(hub, "git", "remote", "add", "upstream", "git@github.com:team/shop.git") -- then origin is a fork
  eq({ git.repo(hub).path, git.repo(hub).remote }, { "team/shop", "upstream" })
  sh(hub, "git", "remote", "remove", "upstream")
  sh(repo, "git", "remote", "add", "upstream", "git@gitlab.example.com:team/shop.git")
  eq(git.repo(repo).remote, "origin")
  sh(repo, "git", "remote", "remove", "upstream")
end)

on_github("the list: what is in the way, draft and merging", function()
  local function node(number, fields)
    return vim.tbl_extend("force", pr({ number = number, reviewThreads = { nodes = {} } }), fields or {})
  end
  local function checks(state)
    return { nodes = { { commit = { statusCheckRollup = { state = state } } } } }
  end
  gh_answer("list", { data = { repository = { viewerDefaultMergeMethod = "SQUASH", pullRequests = { nodes = {
    node(1), node(2, { isDraft = true, reviewThreads = { nodes = { { isResolved = true }, { isResolved = false } } } }),
    node(3, { mergeable = "CONFLICTING", mergeStateStatus = "DIRTY" }), node(4, { mergeStateStatus = "BLOCKED", commits = checks("FAILURE") }),
    node(5, { mergeStateStatus = "BLOCKED", reviewDecision = "REVIEW_REQUIRED", latestOpinionatedReviews = { nodes = { { state = "APPROVED" }, { state = "DISMISSED" } } } }), node(6, { mergeable = "UNKNOWN" }),
    node(7, { mergeStateStatus = "BLOCKED" }), node(8, { mergeStateStatus = "BEHIND", commits = checks("SUCCESS") }),
    node(9, { mergeStateStatus = "UNSTABLE", commits = checks("PENDING") }), node(10, { reviewDecision = "CHANGES_REQUESTED" }),
  } } } } })
  vim.cmd("Review")
  wait("list", function() return vim.fn.search("#10", "nw") > 0 end)
  assert(vim.fn.getline(1):find("Open pull requests · shop", 1, true))
  eq(vim.tbl_map(function(text)
    return vim.trim((text:gsub("^    #%d+%s+○ to review%s+", ""):gsub("%s+Better cart  %(bo%)$", "")))
  end, vim.api.nvim_buf_get_lines(0, 3, -1, false)), {
    "✓ ready", "◌ draft  ◆ 1 thread", "✗ conflicts", "✗ checks failed", "● 1 approval  ● approval missing", "◌ checking…",
    "● blocked by the rules of the branch", "● behind the target branch", "● checks running", "● changes requested",
  })
  local ui_open, opened = vim.ui.open, nil
  vim.ui.open = function(link) opened = link end
  keys("gp")
  vim.ui.open = ui_open
  eq(opened, "https://github.com/acme/shop/actions")
  local confirm, question = vim.fn.confirm, nil
  vim.fn.confirm = function(q) question = q return 1 end
  messages = {}
  vim.fn.search("#1 ")
  keys("<C-S-d>")
  wait("draft", function() return said("#1 is a draft") end)
  assert(gh_posts()[1].to:find("convertPullRequestToDraft", 1, true))
  vim.fn.search("#1 ")
  keys("<C-S-m>")
  eq(question, "Merge this into main (squash)? This cannot be undone. You have not reviewed all of it.\n#1 Better cart")
  wait("merged", function() return said("Merged #1 into main") end)
  eq(gh_posts()[2], { to = "pulls/1/merge -X PUT", data = { sha = head, merge_method = "squash" } })
  result(function(cb) require("better-review.github").close(hub_repo, 1, cb) end)
  eq(gh_posts()[3], { to = "pulls/1 -X PATCH", data = { state = "closed" } })
  vim.fn.confirm = confirm
end)

on_github("threads: their places, answers, and lines far from any change", function()
  -- An older version with one more line on top, and a line that is not there any more
  write(hub .. "/src/cart.lua", numbered(100, { [1] = { "top", "line 1" } }))
  local older = commit(hub, "older")
  sh(hub, "git", "reset", "-q", "--hard", base)
  local link = "https://github.com/acme/shop/pull/5#"
  local blob = "https://github.com/acme/shop/blob/"
  gh_threads({
    reviewThreads = {
      gh_thread(1, "added", { line = 50, startLine = 49, originalLine = 50 }, { viewerDidAuthor = true }),
      gh_thread(2, "removed", { diffSide = "LEFT", line = 90, originalLine = 90, isResolved = true }),
      gh_thread(3, "both", { line = 51, startLine = 50, originalLine = 51, originalStartLine = 50, startDiffSide = "LEFT" }),
      gh_thread(4, "gone", { originalLine = 7, originalStartLine = 5, startDiffSide = "RIGHT" }, { originalCommit = { oid = older } }),
      gh_thread(5, "file", { subjectType = "FILE", line = 1 }),
      gh_thread(6, blob .. head .. "/src/cart.lua#L20-L22\n\nfar", { subjectType = "FILE" }),
      gh_thread(7, blob .. older .. "/src/cart.lua#L21\r\n\r\nmoved", { subjectType = "FILE" }),
      gh_thread(8, blob .. older .. "/src/cart.lua#L91\n\nlost", { subjectType = "FILE" }),
      gh_thread(9, "not submitted", { line = 50 }, { state = "PENDING" }),
    },
    comments = { gh_comment(3, "Answer to " .. link .. "issuecomment-2\n\nyes"), gh_comment(2, "whole?", { isMinimized = true }),
      gh_comment(4, "Answer to " .. link .. "issuecomment-9\n\nto nothing") },
    reviews = { gh_comment(5, "fine", { viewerDidAuthor = true }), gh_comment(6, ""), gh_comment(7, "later", { state = "PENDING" }) },
  })
  local threads = result(function(cb) require("better-review.github").threads(hub_repo, 5, { base = base, head = head }, cb) end)
  local got = {}
  for _, t in ipairs(threads) do
    got[#got + 1] = { t.id, t.side or "", t.line or 0, t.from or 0, t.outdated == true, t.resolved, vim.iter(t.notes):map(function(n) return n.body end):join("|") }
  end
  eq(got, {
    { "issuecomment-2", "", 0, 0, false, true, "whole?|yes" },
    { "issuecomment-4", "", 0, 0, false, false, "Answer to " .. link .. "issuecomment-9\n\nto nothing" },
    { "pullrequestreview-5", "", 0, 0, false, false, "fine" },
    { "1", "new", 50, 0, false, false, "added" },
    { "2", "old", 90, 0, false, true, "removed" },
    { "3", "new", 51, 0, false, false, "both" },
    { "4", "new", 7, 5, true, false, "gone" },
    { "5", "", 0, 0, false, false, "file" },
    { "6", "new", 22, 20, false, false, "far" },
    { "7", "new", 20, 20, false, false, "moved" },
    { "8", "old", 91, 91, true, false, "lost" },
  })
  eq(threads[6].first, { side = "old", line = 50 })
  eq({ threads[4].notes[1].edit, threads[3].notes[1].edit, threads[5].notes[1].edit }, { "pulls/comments/1", "pulls/5/reviews/5" })
  eq(threads[11].origin.base, older)

  local github = require("better-review.github")
  result(function(cb) github.edit(hub_repo, 5, vim.tbl_extend("force", threads[9].notes[1], { edit = "pulls/comments/6" }), "new", cb) end)
  result(function(cb) github.resolve(hub_repo, 5, "1", true, cb) end)
  result(function(cb) github.resolve(hub_repo, 5, "issuecomment-2", false, cb) end)
  assert(result(function(cb) github.delete(hub_repo, 5, threads[3].notes[1], cb) end):find("only be changed", 1, true))
  local sent = gh_posts()
  eq(sent[1], { to = "pulls/comments/6 -X PATCH", data = { body = blob .. head .. "/src/cart.lua#L20-L22\n\nnew" } })
  assert(sent[2].to:find("{ resolveReviewThread(", 1, true) and sent[2].to:find("id=T1", 1, true), sent[2].to)
  assert(sent[3].to:find("unminimizeComment", 1, true) and sent[3].to:find("id=N2", 1, true), sent[3].to)
  eq(#sent, 3)
end)

on_github("comments are sent to their place", function()
  local github = require("better-review.github")
  result(function(cb) github.mr(hub_repo, 5, cb) end)
  local mr = github.cached(hub_repo, 5)
  eq({ mr.base, mr.head, mr.description }, { base, head, "About carts" })
  local cart, drafts = by_path["src/cart.lua"], require("better-review.drafts")
  local function send(side, line, from, fields)
    local draft = drafts.new({ file = cart, side = side, line = line, from = from or line, first = fields and fields.first }, mr)
    local position = vim.tbl_extend("force", drafts.position(draft, files, mr), fields and fields.position or {})
    local before = #gh_posts()
    local id = result(function(cb) github.send(hub_repo, 5, { body = "hi", position = position }, cb) end)
    local sent = vim.list_slice(gh_posts(), before + 1)
    return sent[#sent], id, #sent
  end
  local function at(line, side, start_line, start_side)
    return { to = "pulls/5/comments -X POST", data = { body = "hi", path = "src/cart.lua", commit_id = head, line = line, side = side, start_line = start_line, start_side = start_side } }
  end
  local sent, id = send("new", 51)
  eq({ sent, id }, { at(51, "RIGHT"), "77" })
  eq((send("new", 51, 50)), at(51, "RIGHT", 50, "RIGHT"))
  eq((send("old", 90)), at(90, "LEFT"))
  eq((send("old", 12)), at(12, "LEFT")) -- unchanged, written in the left half
  eq((send("old", 90, 89)), at(90, "LEFT", 89, "LEFT"))
  eq((send("new", 51, 51, { first = { side = "old", line = 50, text = "line 50" } })), at(51, "RIGHT", 50, "LEFT"))

  -- GitHub only takes lines close to a change
  local function on_file(sha, lines)
    return { to = "pulls/5/comments -X POST", data = { body = "https://github.com/acme/shop/blob/" .. sha .. "/src/cart.lua#" .. lines .. "\n\nhi",
      path = "src/cart.lua", commit_id = head, subject_type = "file" } }
  end
  gh_answer("refuse", "")
  write(temp .. "/gh-refuse", '{"message":"Validation Failed","errors":[{"message":"could not be resolved"}]}')
  eq((send("new", 22, 20)), on_file(head, "L20-L22"))
  eq((send("old", 70)), on_file(head, "L72")) -- on the right, two lines were added above
  os.remove(temp .. "/gh-refuse")
  local _, _, tries = send("old", 90, 90, { position = { base_sha = head } })
  eq(tries, 1) -- not a line of the base: GitHub would take the number for another line
  eq(gh_posts()[#gh_posts()], on_file(head, "L90"))

  result(function(cb) github.send(hub_repo, 5, { body = "yes", reply_to = "12" }, cb) end)
  result(function(cb) github.send(hub_repo, 5, { body = "yes", reply_to = "issuecomment-3" }, cb) end)
  eq(result(function(cb) github.send(hub_repo, 5, { body = "all" }, cb) end), "issuecomment-77")
  local all = gh_posts()
  eq(vim.list_slice(all, #all - 2), {
    { to = "pulls/5/comments/12/replies -X POST", data = { body = "yes" } },
    { to = "issues/5/comments -X POST", data = { body = "Answer to https://github.com/acme/shop/pull/5#issuecomment-3\n\nyes" } },
    { to = "issues/5/comments -X POST", data = { body = "all" } },
  })
  eq(result(function(cb) github.approve(hub_repo, 5, base, cb) end), "there are newer commits, open it again to see them")
end)

on_github("a review from start to end", function()
  gh_threads({ reviewThreads = { gh_thread(1, "why?", { line = 10, originalLine = 10 }) }, comments = { gh_comment(2, "whole?") } })
  vim.cmd("silent! %bwipeout!") -- the review before this one
  open("https://github.com/Acme/shop/pull/5")
  local function has(text) return vim.fn.search("\\V" .. text, "nw") > 0 end
  wait("comments", function() return has("why?") and has("whole?") end)
  assert(list_text():find("#5 Better cart", 1, true) and list_text():find("merge: ◆ 1 thread", 1, true), list_text()) -- the other one is optional
  assert(vim.g.ReviewOpen:find("https://github.com/acme/shop/pull/5", 1, true))
  assert(io.open(temp .. "/wt.log"):read("*a"):find("switch pr:5", 1, true))
  keys("gg/why<CR>c")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "because" })
  keys("<CR>")
  wait("posted", function() return said("Comment posted") end)
  keys("gg/whole<CR>x")
  wait("resolved", function() return said("Comment resolved") end)
  local ui_select, choices = vim.ui.select, nil
  vim.ui.select = function(items, _, cb)
    choices = vim.tbl_map(function(item) return item[1] end, items)
    cb(items[1])
  end
  local confirm = vim.fn.confirm
  vim.fn.confirm = function() return 1 end
  keys("S")
  vim.ui.select, vim.fn.confirm = ui_select, confirm
  eq(choices, { "Approve (not reviewed yet)", "Merge (not ready: ◆ 1 thread)", "Make it a draft", "Tell an agent to rebase (no conflicts)", "Chapterize", "Close without merging" })
  wait("not approved", function() return said("Not approved: GitHub does not allow you to approve your own pull request") end)
  eq(gh_posts()[#gh_posts()], { to = "pulls/5/reviews -X POST", data = { event = "APPROVE", commit_id = head } })
  local text = require("better-review.github").answer(hub_repo, 5, "CLAUDE: ")
  assert(text:find("repos/acme/shop/pulls/5/comments/ID/replies", 1, true) and text:find("Answer to https://github.com/acme/shop/pull/5#ID", 1, true), text)
  for _, message in ipairs(messages) do
    assert(not message:find("GitLab", 1, true) and not message:find("merge request", 1, true), message)
  end
  keys("q")
  vim.cmd.cd(repo)
end)

---Opens a review of local changes in a new project
---@param before table<string, string> the files in the last commit
---@param after table<string, string> the files on disk
---@return table view
local function local_review(name, before, after)
  local dir = vim.uv.fs_realpath(temp) .. "/" .. name
  vim.fn.mkdir(dir)
  sh(dir, "git", "init", "-qb", "main")
  for path, text in pairs(before) do
    write(dir .. "/" .. path, text)
  end
  commit(dir, "base")
  for path, text in pairs(after) do
    write(dir .. "/" .. path, text)
  end
  vim.cmd.cd(dir)
  vim.g.review_hide_commits = true -- there is one entry in it
  vim.cmd("Review local")
  wait("local review", function() return list_text():find("reviewed: ", 1, true) ~= nil end)
  local _, view = debug.getupvalue(vim.fn.maparg("r", "n", false, true).callback, 2)
  return view
end
local function done(setting)
  keys("q")
  vim.g["review_" .. setting] = nil
  local store = require("better-review.store")
  local toggled = store.read("settings")
  toggled[setting] = nil
  store.write("settings", nil, toggled)
  vim.cmd.cd(repo)
end
---What the new half says, without the unchanged lines; both halves have to be equally long
local function shown_rows(view)
  eq(view.one_column or #vim.api.nvim_buf_get_lines(view.buf.old, 0, -1, false) == vim.api.nvim_buf_line_count(view.buf.new), true)
  return vim.iter(view.all):map(function(row)
    if row.kind == "header" or row.kind == "closed" or row.kind == "comment" or row.change then
      return vim.trim(rows.text(row, row.kind == "line" and rows.side(row) or row.side or "new"))
    end
  end):totable()
end
local function thread_at(path, line_, resolved)
  return { { id = "t", path = path, side = "new", line = line_, resolved = resolved, notes = { { author = "Ann", at = "", body = "why?" } } } }
end

test("closed tests: one line for all of them, which counts until it is marked", function()
  local tests_ = require("better-review.tests")
  tests_.modules.lua = { hint = "-- tests", find = function(_, source) -- there may be no parser for Rust here
    for i, text in ipairs(diff.lines(source)) do
      if text == "-- tests" then
        return { { i, #diff.lines(source) } }
      end
    end
  end }
  local code = numbered(40):gsub("line (%d+)", "local l%1") .. "-- tests\n" .. numbered(40):gsub("line (%d+)", "local t%1")
  local view = local_review("fold", { ["a.lua"] = code, ["tests/b.lua"] = "local b = 1\n" }, {
    ["a.lua"] = code:gsub("local l5\n", "local code\n"):gsub("local t5\n", "local one\n"):gsub("local t30\n", "local two\nlocal three\n"),
    ["tests/b.lua"] = "local b = 20\n",
    ["new.lua"] = "local new = 1\n-- tests\nlocal t = 1\n",
  })
  local off = { "a.lua [M]", "local code", "local one", "local two", "local three", "new.lua [A]", "local new = 1", "-- tests", "local t = 1", "tests/b.lua [M]", "local b = 20" }
  eq(shown_rows(view), off)
  local first = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  keys("gg/local two<CR>\\t")
  local closed = { "a.lua [M]", "local code", "▶ tests · 2 changes · 5 changed lines", "new.lua [A]", "local new = 1", "▶ tests · 1 change · 2 changed lines", "▶ tests/b.lua [M] · 2 changed lines" }
  eq(shown_rows(view), closed)
  eq(vim.trim(line()), closed[3]) -- where the line went
  keys("gg))")
  eq(vim.trim(line()), closed[3])
  keys("<CR>")
  eq(line(), "local one")
  keys("\\t\\t") -- off, and closed again
  eq(shown_rows(view), closed)
  assert(view:go_to_line("a.lua", 71, 0, "local two") and line() == "local two")
  keys("\\t")
  eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), first)
  for _, layout in ipairs({ function() end, view.toggle_one_column, view.toggle_one_file }) do
    keys("\\t")
    layout(view)
    view:set_threads(thread_at("a.lua", 46, false)) -- an open one: only what is behind it is closed
    assert(vim.tbl_contains(shown_rows(view), "local one") and vim.iter(view.all):any(function(row) return row.thread end))
    view:set_threads(thread_at("a.lua", 46, true))
    assert(vim.tbl_contains(shown_rows(view), "▶ tests · 2 changes · 5 changed lines · 1 comment"), vim.inspect(shown_rows(view)))
    keys("gg]n")
    assert(line():find("Ann", 1, true), line())
    view:close_again("fold_tests")
    view:set_threads(thread_at("a.lua", 46, true))
    keys("G[n")
    assert(line():find("Ann", 1, true), line())
    view:close_again("fold_tests")
    view:set_threads({})
    layout(view)
    keys("\\t")
  end
  keys("\\tgg))m")
  eq({ shown_rows(view)[3], view:progress(view.files[1]) }, { "✓ tests reviewed · 2 changes · 5 changed lines", "2/3" })
  eq(line(), "local new = 1")
  keys("gg/tests reviewed<CR>m")
  eq({ shown_rows(view)[3], view:progress(view.files[1]) }, { closed[3] })
  keys("mgg)m")
  eq(view.files[1].reviewed, true)
  tests_.modules.lua = nil
  done("fold_tests")
end)

test("changes of comments are hidden, but not those that do something", function()
  local lines = {}
  for i = 1, 80 do
    lines[i] = "local l" .. i .. " = " .. i
  end
  lines[10], lines[30], lines[50] = "-- ten", "-- thirty", "---@diagnostic disable"
  local before = table.concat(lines, "\n") .. "\n"
  local view = local_review("comments", { ["a.lua"] = before, ["b.lua"] = "-- one\nlocal b = 1\n", ["c.lua"] = "local a = = 1\n-- one\n" }, {
    ["a.lua"] = before:gsub("%-%- ten", "-- 10\n\n-- ten"):gsub("%-%- thirty\nlocal l31 = 31", "-- 30\n-- why\nlocal l31 = 0 -- new"):gsub("diagnostic disable", "diagnostic enable"),
    ["b.lua"] = "-- two two\nlocal b = 1\n",
    ["c.lua"] = "local a = = 1\n-- two two\n",
  })
  local a = view.files[1]
  local off = { "a.lua [M]", "-- 10", "", "-- 30", "-- why", "local l31 = 0 -- new", "---@diagnostic enable", "b.lua [M]", "-- two two", "c.lua [M]", "-- two two" }
  eq(shown_rows(view), off)
  keys("\\/")
  local on = { "a.lua [M]", "⋯ 1 comment line hidden", "⋯ 3 comment lines hidden", "local l31 = 0 -- new", "---@diagnostic enable", "▶ b.lua [M] ✓ only comments · 2 changed lines", "c.lua [M]", "-- two two" }
  eq(shown_rows(view), on)
  eq({ #view:to_review(a), view.files[2].reviewed, view.files[3].reviewed }, { 2, true, false })
  -- The bar of a change has no holes, in both halves, also not at a comment inside of it
  local function holes()
    local first, last = vim.fn.search("\\d comment lines hidden", "nw"), vim.fn.search("local l31 = 0 -- new", "nw")
    assert(first > 0 and last > first)
    vim.cmd("redraw")
    local out = {}
    for _, win in ipairs({ view.win.old, view.win.new }) do
      for lnum = first - 1, last + 1 do
        local text = vim.api.nvim_eval_statusline(vim.wo[win].statuscolumn, { winid = win, use_statuscol_lnum = lnum }).str
        if (text:find("▌", 1, true) ~= nil) ~= (lnum >= first and lnum <= last) then
          table.insert(out, { win == view.win.old and "old" or "new", lnum, text })
        end
      end
    end
    return out, last - first
  end
  eq({ holes() }, { {}, 1 })
  view:set_threads(thread_at("a.lua", 33, false))
  local found, long = holes()
  eq(found, {})
  assert(long > 2, long)
  view:set_threads({})
  keys("gg)")
  eq(line(), "local l31 = 0 -- new")
  keys("m")
  eq({ line(), view:progress(a) }, { "---@diagnostic enable", "1/2" })
  keys("m")
  eq(a.reviewed, true)
  view:go_to_file(a)
  keys("r")
  eq(shown_rows(view), on)
  keys("gg/3 comment lines<CR><CR>")
  eq(vim.list_slice(shown_rows(view), 1, 6), { on[1], on[2], "-- 30", "-- why", "local l31 = 0 -- new", "---@diagnostic enable" })
  assert(view:go_to_line("a.lua", 10, 0, "-- 10") and line() == "-- 10")
  for _, layout in ipairs({ function() end, view.toggle_one_column, view.toggle_one_file }) do
    layout(view)
    view:close_again("hide_comments")
    view:set_threads(thread_at("a.lua", 33, false)) -- on "-- why"
    assert(vim.tbl_contains(shown_rows(view), "-- why") and not vim.tbl_contains(shown_rows(view), "-- 30"), vim.inspect(shown_rows(view)))
    view:set_threads(thread_at("a.lua", 33, true))
    assert(vim.tbl_contains(shown_rows(view), "⋯ 3 comment lines hidden · 1 comment"), vim.inspect(shown_rows(view)))
    assert(view:go_to_thread("t") and line():find("Ann", 1, true), line())
    view:set_threads({})
    layout(view)
  end
  view.opened = {}
  keys("\\/")
  eq(shown_rows(view), off)
  done("hide_comments")

  local only = require("better-review.only_comments")
  local function lines_of(old, new, change)
    return only.lines({ path = "a.c", old_path = "a.c", status = "M", old_lines = diff.lines(old), new_lines = diff.lines(new), changes = { change } }, change)
  end
  eq(lines_of("int a;\nint b;\n", "/*\nint a;\n*/\nint b;\n", { old = 1, old_n = 0, new = 1, new_n = 1 }), nil) -- the code below it is gone
end)

test("the top line has a word for each setting that is on, and in a narrow window these are cut first", function()
  local view = local_review("words", { ["a.lua"] = "a\n" }, { ["a.lua"] = "a a\n" })
  local function top(room)
    return (view:badges(room):gsub("%%#.-#", ""))
  end
  view.ignore_space = false
  eq(top(), "")
  view.ignore_space = true
  keys("\\/\\t\\f")
  view:set_mode("REVIEW")
  view.part = "2 of 5 commits"
  eq(top(), " spaces · comments · tests · moved files  2 of 5 commits  REVIEW ")
  eq(top(55), " spaces · comments · tests · …  2 of 5 commits  REVIEW ")
  eq(top(10), " 2 of 5 commits  REVIEW ")
  local wide = vim.o.columns
  for _, columns in ipairs({ 260, 150, 120 }) do
    vim.o.columns = columns
    vim.cmd("wincmd =")
    local win = view.win.new
    local shown = vim.api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true, maxwidth = vim.fn.winwidth(win) })
    assert(shown.str:find("2 of 5 commits  REVIEW .*%+1 %-1"), shown.str)
    eq({ columns, shown.str:find("moved files", 1, true) ~= nil }, { columns, columns == 260 })
  end
  vim.o.columns = wide
  view:set_mode(nil)
  keys("\\/\\t\\f")
  done("fold_tests")
end)

test("the box with the commits is there for a single one too, and its key closes and opens it", function()
  local view = local_review("one-commit", { ["a.txt"] = "1\n" }, { ["a.txt"] = "2\n" })
  wait("commits", function() return #view.commits > 0 end)
  eq(#view.commits, 1)
  view:show_box(true)
  vim.g.review_hide_commits = nil
  assert(view.win.commits)
  keys("zc")
  eq({ view.win.commits, vim.g.review_hide_commits }, { nil, true })
  keys("zc")
  assert(view.win.commits and vim.api.nvim_win_is_valid(view.win.commits))
  messages = {}
  keys("]g")
  assert(said("There is nothing to pick from"), vim.inspect(messages))
  keys("gc<Space>") -- it cannot be taken out: nothing would be left
  eq(view.review.picked, nil)
  keys("q")
end)

test("M marks all changes that are the same", function()
  local function file(from)
    return numbered(30, { [10] = from })
  end
  local before, after = {}, {}
  for _, name in ipairs({ "a", "b", "c" }) do
    before[name .. ".lua"], after[name .. ".lua"] = file("  old_name(1)"), file("  new_name(1, 2)")
  end
  after["b.lua"] = after["b.lua"]:gsub("line 20", "line 20 changed"):gsub("line 30", "    new_name(1, 2)")
  after["c.lua"] = after["c.lua"]:gsub("  new_name", "      new_name"):gsub("line 20", "  new_name(1, 2)")
  before["Cargo.lock"], after["Cargo.lock"] = file("  old_name(1)"), file("  new_name(1, 2)")
  local view = local_review("same", before, after)
  local function hints()
    return vim.iter(view.all):map(function(row) return row.same end):totable()
  end
  eq(hints(), { 3, 3, 3 })
  local store, write_, writes = require("better-review.store"), nil, 0
  write_, store.write = store.write, function(...)
    writes = writes + (select(2, ...) == nil and select(1, ...) == view.review.id and 1 or 0)
    return write_(...)
  end
  for _, layout in ipairs({ function() end, view.toggle_one_column, view.toggle_one_file }) do
    layout(view)
    view:set_threads(thread_at("c.lua", 10, false))
    messages, writes = {}, 0
    keys("gg/_name<CR>M")
    eq({ writes, said("Reviewed: 3 changes in 3 files") }, { 1, true })
    eq(vim.tbl_map(function(f) return f.reviewed or view:progress(f) end, vim.list_slice(view.files, 2, 4)), { true, "1/3", "1/2" })
    assert(vim.iter(view.all):any(function(row) return row.thread end) and vim.tbl_contains(shown_rows(view), "new_name(1, 2)"), "an open comment")
    eq({ view:row().file.path, view:row().old or view:row().new, view:row().change }, { "b.lua", 20, true })
    messages = {}
    keys("gg/✓ reviewed<CR>M")
    eq({ said("Not reviewed anymore: 3 changes in 3 files"), view.files[2].reviewed, view:progress(view.files[3]) }, { true, false })
    view:set_threads({})
    layout(view)
  end
  store.write = write_
  vim.api.nvim_set_current_win(view.win.new)
  keys("gg/line 20 changed<CR>M") -- only once in here: like m
  eq(view:progress(view.files[3]), "1/3")
  view:toggle_space() -- the one in c.lua has other spaces, which never count
  eq(hints(), { 3, 3, 3 })
  done("same_changes")
end)

test("code map: a tree from main, in the order of the calls", function()
  local function fn(name, first, last, to, more)
    return vim.tbl_extend("force", { name = name, path = "src/main.rs", first = first, last = last, to = to }, more or {})
  end
  local all = {
    fn("main", 1, 9, { { 9, 3 } }),
    fn("run", 11, 19, { { 4, 12 }, { 3, 14 }, { 5, 13 } }, { owner = "Shop" }), -- 5: does not change, and leads nowhere
    fn("pay", 21, 29, { { 6, 22 } }, { owner = "Shop" }),
    fn("open", 31, 39, {}, { owner = "Door" }),
    fn("idle", 41, 49, {}),
    fn("add", 51, 59, {}),
    fn("nobody", 61, 69, {}),
    fn("pays", 71, 79, { { 3, 72 } }, { test = true }),
    fn("start", 91, 92, { { 10, 91 } }), fn("open_shop", 93, 94, { { 11, 93 } }), fn("wait", 95, 96, { { 2, 95 } }),
  }
  local lines = vim.split(numbered(90, { "fn main fn run fn open fn pay fn nobody fn pays" }), "\n", { trimempty = true })
  local function change(line, old_n, new_n)
    return { old = line, old_n = old_n, new = line, new_n = new_n }
  end
  local file = { path = "src/main.rs", old_path = "src/main.rs", status = "M", old_lines = lines, new_lines = lines, marked = {}, reviewed = false,
    changes = { change(22, 1, 2), change(32, 1, 1), change(51, 0, 9), change(62, 1, 0), change(75, 1, 1), change(85, 0, 1), change(89, 0, 1) } }
  local map, drawn = require("better-review.map"), {}
  local others = {
    { kind = "struct", name = "Door", path = "src/main.rs", first = 84, last = 86 },
    { kind = "trait", name = "Pays", path = "src/main.rs", first = 20, last = 30 }, -- only a function in it changes
  }
  local items = map.build(all, others, { file }, function(f) return f.changes end)
  local function draw(opened, room)
    drawn = {}
    map.draw(items, { Tests = true }, opened, room, function(_, parts)
      table.insert(drawn, (table.concat(vim.tbl_map(function(part) return part[1] end, parts)):gsub("%s+$", "")))
    end)
    return drawn
  end
  eq(draw({}, 34)[9], " └ start › … › wait › Shop::run")
  eq(draw({}, 28)[9], " └ start › … › Shop::run")
  eq(draw({}, 20)[9], " └ … › Shop::run")
  local way = vim.iter(items):find(function(item) return item.way end)
  eq(vim.list_slice(draw({ [way.id] = true }, 20), 9, 13), { " └ start", "   › open_shop", "   › wait", "   › Shop::run", "   ├ ~ Door::open +1 -1" })
  draw({}, 80)
  eq(drawn, {
    " + new  ~ changed  - deleted  ✓ reviewed  a › b: a calls b, not changed",
    " …  more steps: Enter opens them, zf opens or closes all  m: reviewed",
    "", " ▼ Types and constants (1)", " + struct Door +1",
    "", " ▼ What calls what, from main (3)",
    " main of src/main.rs", " └ start › open_shop › wait › Shop::run", "   ├ ~ Door::open +1 -1", "   └ ~ Shop::pay +2 -1", "     └ + add +9",
    "", " ▼ No way from main found (1)", " ~ nobody -1",
    "", " ▼ Other changes (1)", " ~ main.rs  src/",
    "", " ▶ Tests (1)",
  })
end)

test("code map: which function calls which, in Rust", function()
  local parser = vim.fs.joinpath(user_data, "site", "parser", "rust.so")
  if not vim.uv.fs_stat(parser) then
    return io.write("(no parser for Rust, skipped) ")
  end
  vim.treesitter.language.add("rust", { path = parser })
  local calls = require("better-review.calls")
  local found, fields = calls.functions([[
struct Shop { door: Arc<Mutex<Door>>, names: Vec<String> }
impl Shop {
    fn run(&mut self, cash: &Cash) {
        self.door.lock().open();
        tokio::select! { _ = self.pay(1) => {} }
        cash.open();
        self.names.join(",");
        helper::<u8>();
    }
    async fn pay(&self, _: u8) { Self::new(); }
    fn new() {}
}
impl Door { fn open(&self) {} }
impl Cash { fn open(&self) {} fn join(&self) {} }
impl Gate for Door { fn shut(&self) {} }
trait Gate { fn shut(&self) {} }
fn helper<T>() {}
fn close(gate: &impl Gate) { gate.shut(); Cash::new(1).join(); }
#[test]
fn works() { helper::<u8>(); }
]])
  for _, fn in ipairs(found) do
    fn.path = "src/lib.rs"
  end
  local got = {}
  for _, fn in ipairs(calls.link(found, { ["src/lib.rs"] = fields })) do
    got[(fn.owner or "") .. "." .. fn.name] = #fn.to > 0 and vim.tbl_map(function(to)
      return (found[to[1]].owner or "") .. "." .. found[to[1]].name .. " " .. to[2]
    end, fn.to) or nil
    eq(fn.test or false, fn.name == "works")
  end
  for _, to in pairs(got) do
    table.sort(to)
  end
  eq(got, { ["Shop.run"] = { ".helper 8", "Cash.open 6", "Door.open 4", "Shop.pay 5" }, ["Shop.pay"] = { "Shop.new 10" }, [".works"] = { ".helper 20" }, [".close"] = { "Cash.join 18", "Door.shut 18", "Gate.shut 18" } })
end)

test("code map: next to the code, but only for Rust", function()
  local site = vim.fs.joinpath(user_data, "site")
  if not vim.uv.fs_stat(site .. "/parser/rust.so") then
    return io.write("(no parser for Rust, skipped) ")
  end
  vim.opt.rtp:append(site)
  local function has(text) return list_and_map():find(text, 1, true) ~= nil end
  local rust, map = "fn main() {\n    run();\n}\n\nfn run() {}\n", require("better-review.map")

  messages = {}
  local_review("map1", { ["a.py"] = "a = 1\n" }, { ["a.py"] = "a = 20\n" })
  keys("\\m")
  assert(said("only knows Rust") and has("M a.py"))
  eq(vim.g.review_map, nil)
  keys("q")
  messages, vim.g.review_map = {}, true -- turned on in another review: here it only stays with the files
  local_review("map2", { ["a.py"] = "a = 1\n" }, { ["a.py"] = "a = 20\n" })
  assert(not said("only knows Rust") and has("M a.py"))
  keys("q")

  local_review("map3", { ["a.py"] = "a = 1\n", ["src/main.rs"] = rust }, { ["a.py"] = "a = 20\n", ["src/main.rs"] = rust:gsub("run%(%) {}", "run() { new() }") .. "\nfn new() {}\n" })
  wait("map", function() return has("main of") end)
  assert(has("~ run +1 -1") and has("+ new +") and has("~ a.py"), list_and_map())
  assert(has("M main.rs")) -- the file list stays
  local _, view = debug.getupvalue(vim.fn.maparg("r", "n", false, true).callback, 2)
  local function order()
    local wins = vim.tbl_filter(function(name) return view.win[name] end, { "files", "old", "new", "map" })
    table.sort(wins, function(a, b) return vim.api.nvim_win_get_position(view.win[a])[2] < vim.api.nvim_win_get_position(view.win[b])[2] end)
    return table.concat(wins, " ")
  end
  local function widths() return math.abs(vim.api.nvim_win_get_width(view.win.old) - vim.api.nvim_win_get_width(view.win.new)) end
  eq(order(), "files old new map")
  assert(widths() <= 1, widths())
  eq(vim.api.nvim_get_current_win(), view.win.new)
  keys("<Tab>")
  eq(vim.api.nvim_get_current_win(), view.win.map)
  keys("<Tab>")
  eq(vim.api.nvim_get_current_win(), view.win.files)
  view:toggle_one_column()
  eq(order(), "files new map")
  view:toggle_one_column()
  eq(order(), "files old new map")
  -- r in the file list is still about files, and Enter in the map goes to the code
  vim.fn.search("main.rs")
  keys("r")
  assert(has("✓ M main.rs"), list_and_map())
  keys("r")
  vim.api.nvim_set_current_win(view.win.map)
  vim.fn.search("+ new +")
  keys("<CR>")
  eq({ vim.api.nvim_get_current_win(), line() }, { view.win.new, "fn new() {}" })
  -- The chapters and the map at the same time
  view:set_chapters({ story = "Runs.", spots = {}, list = { { title = "All", why = "It runs.", files = view.files } } })
  view:show(view.files)
  assert(has("1 All  0/2") and has("main of"), list_and_map())
  view:set_chapters(nil)
  view:show(view.files)
  vim.api.nvim_set_current_win(view.win.map)
  keys("\\m")
  eq({ order(), vim.api.nvim_get_current_win() }, { "files old new", view.win.new })
  assert(widths() <= 1, widths())
  assert(has("M main.rs") and not has("main of"))
  eq(vim.g.review_map, false)
  keys("\\m")
  assert(has("main of"))
  keys("\\mq")

  local fetch = map.fetch
  map.fetch = function(_, _, cb) cb("broken") end
  local_review("map4", { ["src/main.rs"] = rust }, { ["src/main.rs"] = rust .. "\n" .. rust:gsub("main", "other") })
  keys("\\m")
  assert(said("broken") and has("M main.rs"), list_and_map())
  map.fetch = fetch
  done("map")
  vim.opt.rtp:remove(site)
end)

test("code map: m ticks off one function, deleted ones have a name, and how many others call it", function()
  local site = vim.fs.joinpath(user_data, "site")
  if not vim.uv.fs_stat(site .. "/parser/rust.so") then
    return io.write("(no parser for Rust, skipped) ")
  end
  vim.opt.rtp:append(site)
  vim.g.review_map = true
  local main = "mod shop;\n\nfn main() {\n    shop::open();\n    helper();\n}\n\nfn helper() {\n    shop::open();\n}\n"
  local view = local_review("map5", {
    ["src/main.rs"] = main .. "\nfn old_one() {\n    helper();\n}\n\nfn close() {\n    helper();\n}\n\nfn last(a: u8) {}\n",
    ["src/gone.rs"] = "use a;\n\nimpl Gone {\n    fn away(&self) {}\n}\n",
  }, {
    ["src/main.rs"] = main .. "\nfn last(b: u8) {}\n", -- still there, only its line has changed
    ["src/shop.rs"] = "pub fn open() {\n    lock();\n}\n\nfn lock() {}\n\npub fn close() {\n    lock();\n}\n",
  })
  vim.fn.delete("src/gone.rs")
  keys("q")
  vim.cmd("Review local")
  local function has(text) return list_and_map():find(text, 1, true) ~= nil end
  wait("map", function() return has("Deleted functions") end)
  _, view = debug.getupvalue(vim.fn.maparg("r", "n", false, true).callback, 2)
  assert(has("+ shop::open +3 (+1 caller)") and has("+ shop::lock +1 (+1 caller)") and has("+ shop::close +3\n"), list_and_map())
  assert(has("Deleted functions (3)") and has("- Gone::away -1\n") and has("- old_one -3\n") and has("- close -3 now in src/shop.rs"), list_and_map())
  assert(has("~ last +1 -1") and not has("- last") and has("- gone.rs") and not has("~ main.rs"), list_and_map())

  local function on(text)
    vim.api.nvim_set_current_win(view.win.map)
    assert(vim.fn.search("\\V" .. text, "w") > 0, text .. "\n" .. list_and_map())
  end
  local function file(path) return vim.iter(view.files):find(function(f) return f.path == path end) end
  -- A new file is one change: each function has its own mark, and the last one marks the file
  on("shop::lock")
  local here = line()
  keys("m")
  assert(has("✓ shop::lock") and has("+ shop::open") and has("+ shop::close") and not file("src/shop.rs").reviewed, list_and_map())
  assert(line():find("✓ shop::lock", 1, true), here .. line())
  on("shop::open") keys("m")
  on("shop::close +") keys("m")
  assert(file("src/shop.rs").reviewed and has("reviewed: 1 of 3"), list_and_map())
  keys("u")
  assert(has("✓ shop::open") and has("+ shop::close") and not file("src/shop.rs").reviewed, list_and_map())
  keys("m")
  on("shop::open") keys("m") -- off: only this one
  assert(has("+ shop::open") and has("✓ shop::lock") and has("✓ shop::close") and not file("src/shop.rs").reviewed, list_and_map())
  -- They are saved, and stay when another function in the same change is changed
  keys("q")
  write("src/shop.rs", "pub fn open() {\n    lock();\n    lock();\n}\n\nfn lock() {}\n\npub fn close() {\n    lock();\n}\n")
  vim.cmd("Review local")
  wait("map again", function() return has("+ shop::open +4") end)
  _, view = debug.getupvalue(vim.fn.maparg("r", "n", false, true).callback, 2)
  assert(has("✓ shop::lock") and has("✓ shop::close"), list_and_map())
  -- The mark of the whole change goes: so do those of its functions
  on("shop::open") keys("m")
  assert(file("src/shop.rs").reviewed)
  vim.api.nvim_set_current_win(view.win.new)
  view:go_to_file(file("src/shop.rs"))
  keys("r")
  assert(has("+ shop::lock") and has("+ shop::close"), list_and_map())

  on("Deleted functions") keys("m")
  assert(said("Nothing to review in this line"))
  on("old_one") keys("m")
  assert(has("✓ old_one") and has("- close"), list_and_map())
  on("Gone::away") keys("<CR>")
  eq({ vim.api.nvim_get_current_win(), vim.trim(line()) }, { view.win.old, "fn away(&self) {}" })
  view:show_map_line()
  local at = view:map_line()
  assert(vim.api.nvim_buf_get_lines(view.buf.map, at - 1, at, false)[1]:find("Gone::away", 1, true))
  done("map")
  vim.opt.rtp:remove(site)
end)

---@return boolean whether nvim has them now
local function has_parsers(...)
  for _, language in ipairs({ ... }) do
    local parser = vim.fs.joinpath(user_data, "site", "parser", language .. ".so")
    if not vim.uv.fs_stat(parser) then
      io.write(("(no parser for %s, skipped) "):format(language))
      return false
    end
    vim.treesitter.language.add(language, { path = parser })
  end
  return true
end

test("what is real code", function()
  if not has_parsers("rust", "python") then
    return
  end
  local real_code = require("better-review.real_code")
  local function real(path, old, new, fields)
    local file = vim.tbl_extend("force", { path = path, old_path = path, status = "M", old_lines = diff.lines(old), new_lines = diff.lines(new), hunks = {},
      changes = vim.tbl_map(function(h)
        return { old = h[2] == 0 and h[1] + 1 or h[1], old_n = h[2], new = h[4] == 0 and h[3] + 1 or h[3], new_n = h[4] }
      end, vim.text.diff(old, new, { result_type = "indices" })) }, fields or {})
    return real_code.has_code(file, file)
  end
  for _, path in ipairs({ "README", "docs/cart.md", "LICENSE.txt", "tests/cart.rs" }) do
    eq({ path, real(path, "a\n", "b\n") }, { path, false })
  end
  for _, path in ipairs({ "requirements.txt", "CMakeLists.txt", "words.txt", "Cargo.lock", "Cargo.toml", "cart.sql", "a.unknown" }) do
    eq({ path, real(path, "a = 1\n", "a = 2\n") }, { path, true })
  end
  eq(real("tests/cart.rs", "a\n", "b\n", { old_path = "src/cart.rs", status = "R" }), true) -- code that is gone from there
  eq(real("src/cart.rs", "a", "a", { old_path = "src/old.rs", status = "R" }), true) -- nothing to go by
  local rest = "fn a() {}\n\n#[cfg(test)]\nmod tests {\n    fn b() {}\n}\n"
  local function rust(old, new) return real("src/cart.rs", old .. rest, new .. rest) end
  eq(rust("use a;\n", "use a::{\n    // why\n    B,\n\n    C,\n};\n\n// two\nuse d;\n"), false)
  eq(real("src/cart.rs", "use a;\n" .. rest, "use b;\n" .. rest:gsub("fn b", "fn c")), false) -- and a test
  eq(rust("", "use a; // why\n"), true)
  eq(rust("", "use a; fn c() {}\n"), true)
  eq(rust("", "use a;\nfn c() {}\n"), true)
  eq(rust("", "pub use a;\n"), true)
  eq(rust("", "#[cfg(unix)]\nuse a;\n"), true)
  eq(rust("", "// SAFETY: fine\n"), true)
  eq(rust("", "use a::{;\n"), true) -- not understood
  eq(rust('const A: &str = "a\nb";\n', 'const A: &str = "a\n\nb";\n'), true) -- an empty line in a string
  eq(real("src/new.rs", "", "// new\nuse a;\n", { status = "A" }), false)
  local function python(old, new) return real("cart.py", old .. "a = 1\n", new .. "a = 1\n") end
  eq(python("import a\n", "from a import (\n    b,\n    c,\n)\nimport d.e as f\n"), false)
  eq(python("import a\n", "import a; b = 1\n"), true)
  eq(python("import a\n", "import a  # noqa\n"), true)
end)

test("only real code: hides the rest, marks nothing, and gives back what was there", function()
  if not has_parsers("rust") then
    return
  end
  local function code(first, last, in_test)
    return "use a::A;\n" .. first .. "\nfn f() {\n    // one\n    " .. last .. ";\n}\n\nfn g() {}\n\nfn h() {}\n\nfn i() {}\n\n#[cfg(test)]\nmod tests {\n    fn t() { " .. in_test .. " }\n}\n"
  end
  local before = { ["README.md"] = "one\n", ["src/a.rs"] = code("", "x()", "x()"), ["src/b.rs"] = "use a::A;\n\nfn b() {}\n", ["src/c.rs"] = "fn c() {}\n", ["tests/d.rs"] = "fn d() {}\n" }
  local view = local_review("real", before, {
    ["README.md"] = "two two\n",
    ["src/a.rs"] = code("use b::{\n    B,\n    C,\n};\n// why\n", "y(1)", "y()"),
    ["src/b.rs"] = "use b::B;\n\nfn b() {}\n",
    ["src/c.rs"] = "fn c() { c() }\n",
    ["tests/d.rs"] = "fn d() { d() }\n",
  })
  vim.g.review_fold_tests = true
  view.review:show_files(view.files, view.review.shown)
  keys("gg/▶ tests<CR><CR>") -- closed by its own setting, and opened
  local function info() return list_text():match("reviewed:[^\n]*") or list_text():match("✓ ALL[^\n]*") end
  local function hidden() return list_text():match("(%d+) without real code %(\\x%)") end
  local function texts() return vim.api.nvim_buf_get_lines(view.buf.new, 0, -1, false) end
  local function state() return { texts(), vim.deepcopy(view.opened), vim.deepcopy(view.folded), list_text(), view:badges() } end
  local store, off = require("better-review.store"), state()
  local a = vim.iter(view.files):find(function(file) return file.path == "src/a.rs" end)
  local on = { "src/a.rs [M]", "⋯ 1 comment line hidden", "⋯ 4 import lines hidden", "y(1);", "▶ tests · 1 change · 2 changed lines", "src/c.rs [M]", "fn c() { c() }" }
  messages = {}
  keys("gg\\x")
  assert(said("Only real code: on"))
  eq(shown_rows(view), on)
  eq({ info(), store.read("settings").real_code, vim.g.review_fold_tests, vim.g.review_hide_comments == true }, { "reviewed: 0 of 2", true, true, false })
  assert(view:badges():find("real code", 1, true), view:badges())
  assert(not list_text():find("README", 1, true) and list_text():find("a.rs", 1, true), list_text())
  keys("\\x")
  eq(state(), off)

  -- Enter opens the row; it is closed again the next time
  keys("\\xgg/import lines<CR><CR>")
  eq(vim.list_slice(shown_rows(view), 1, 7), { on[1], on[2], "use b::{", "B,", "C,", "};", on[4] })
  keys("\\x")
  eq(state(), off)
  keys("\\x")
  eq(shown_rows(view), on)

  -- An open comment keeps its line, and its file
  view:set_threads(thread_at("src/a.rs", 3, false))
  assert(vim.tbl_contains(shown_rows(view), "B,") and vim.tbl_contains(shown_rows(view), "⋯ 3 import lines hidden"), vim.inspect(shown_rows(view)))
  view:set_threads(thread_at("tests/d.rs", 1, false))
  eq(hidden(), "2")
  view:set_threads(thread_at("tests/d.rs", 1, true))
  eq(hidden(), "3")
  view:set_threads({})

  -- The keys go past what is hidden, and mark only what was seen
  local function marks() return store.read(view.review.id) end
  eq(marks(), {})
  keys("gg]c")
  eq(vim.trim(line()), "y(1);")
  keys("m")
  eq({ line(), a.reviewed, a.partly, info() }, { "fn c() { c() }", true, true, "reviewed: 1 of 2" }) -- its imports and tests do not count
  keys("m")
  eq({ info(), vim.tbl_count(marks()) }, { "✓ ALL 2 REVIEWED ", 2 })
  local real, all_code = require("better-review.real_code"), nil
  local function left() -- for the overview
    local count, id = require("better-review.progress").count, "left!1"
    store.write(id, "open", vim.empty_dict())
    count(id, "x", view.files, function(file)
      local has, code = real.has_code(file, view:changed(file)), view:to_review(file, true)
      return has, #code > 0 and vim.iter(code):all(function(change) return file.marked[change.key] ~= nil end)
    end, true)
    all_code = store.read(id, "open")
    return { all_code.code, all_code.rest }
  end
  eq(left(), { 0, 4 }) -- a.rs has something left, and the three hidden ones
  keys("\\x") -- nobody has seen those
  eq({ a.reviewed, a.partly, view:progress(a), view.folded["src/a.rs"], left() }, { false, nil, "1/3", nil, { 0, 4 } })
  keys("\\x")
  eq({ a.reviewed, info(), view.folded["src/a.rs"] }, { true, "✓ ALL 2 REVIEWED ", "auto" })
  view.review:show_files(view.files, view.review.shown) -- as for the next time
  eq({ a.reviewed, a.partly }, { true, true })
  -- Marks on what does not count change nothing about the file, one on its code does
  local rest = select(3, view:to_review(a))
  eq(#rest, 2)
  for _, change in ipairs(rest) do view.review:mark_changes({ { file = a, keys = { [change.key] = true } } }, a, true) end
  eq({ a.reviewed, a.partly }, { true, nil })
  view.review:mark_changes({ { file = a, keys = { [rest[1].key] = true } } }, a, false)
  eq({ a.reviewed, a.partly, a.marked[rest[2].key] }, { true, true, true })
  view.review:mark_changes({ { file = a, keys = { [view:to_review(a)[1].key] = true } } }, a, false)
  eq({ a.reviewed, a.marked[rest[2].key], info() }, { false, true, "reviewed: 1 of 2" })
  for _ = 1, 6 do view.review:undo_mark() end
  eq({ a.reviewed, info(), marks() }, { false, "reviewed: 0 of 2", {} })
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(view.win.files)
  vim.fn.search("src/", "w")
  keys("r") -- the folder: b.rs is in it, but nobody has seen that
  eq({ info(), hidden() }, { "✓ ALL 2 REVIEWED ", "3" })
  vim.fn.search("a.rs", "w")
  keys("M") -- it takes the marks away, also only from those that are shown
  eq(info(), "reviewed: 0 of 2")
  keys("M")
  eq({ marks()["src/b.rs"], marks()["tests/d.rs"], marks()["README.md"] }, {})
  vim.api.nvim_set_current_win(win)

  -- With reviewed files hidden too nothing is left, and it says why
  keys("zr")
  eq({ info(), hidden() }, { "✓ ALL 2 REVIEWED  2 hidden", "3" })
  assert(line():find("No real code left: only tests, docs, imports or comments (\\x shows them)", 1, true), line())
  keys("zr")

  -- A jump brings a file back; its first mark does not take it away, but the last one
  assert(view:go_to_line("src/b.rs", 1, 0, "use b::B;") and line() == "use b::B;")
  eq(hidden(), "2")
  keys("m")
  eq({ hidden(), info() }, { "2", "✓ ALL 3 REVIEWED  1 hidden" })
  local bar = vim.iter(vim.api.nvim_buf_get_extmarks(view.buf.files, -1, 0, -1, { details = true })):find(function(mark) return mark[4].hl_group == "ReviewDone" end)
  eq(vim.api.nvim_buf_get_text(view.buf.files, bar[2], bar[3], bar[2], bar[4].end_col, {}), { " ✓ ALL 3 REVIEWED " })

  -- The other layouts, and a chapter with nothing to show
  for _, layout in ipairs({ view.toggle_one_column, view.toggle_one_file }) do
    layout(view)
    keys("\\x\\x")
    eq(#view.visible, 2)
    layout(view)
  end
  local function chapter(title, ...)
    return { title = title, why = "Why " .. title, files = { ... }, skim = false }
  end
  view.review.chapters = { story = "", spots = {}, on = true, head = view.review.mr.tree or view.review.mr.head, chapters = { chapter("Code", "src/a.rs", "src/c.rs"), chapter("Rest", "README.md", "tests/d.rs") } }
  view.review:show_files(view.files, view.review.shown)
  assert(list_text():find("2 Rest  2 hidden\n", 1, true) and not table.concat(texts(), "\n"):find("Why Rest", 1, true), list_text())
  vim.api.nvim_set_current_win(view.win.files)
  vim.fn.search("2 Rest", "w")
  messages = {}
  keys("r")
  assert(said('All files in "Rest" are hidden'))
  eq(marks()["README.md"], nil)
  vim.api.nvim_set_current_win(win)
  keys("\\x")
  assert(list_text():find("2 Rest  0/2\n", 1, true) and list_text():find("README.md", 1, true), list_text())
  vim.g.review_fold_tests = nil
  done("real_code")
end)

test("only real code: nothing is reviewed by itself, and the code map leaves the same files out", function()
  local site = vim.fs.joinpath(user_data, "site")
  if not has_parsers("rust") then
    return
  end
  vim.opt.rtp:append(site)
  local view = local_review("real2", { ["src/main.rs"] = "fn main() {}\n", ["src/note.rs"] = "// one\nfn n() {}\n" }, {
    ["src/main.rs"] = "fn main() { shop() }\n",
    ["src/note.rs"] = "// two two\nfn n() {}\n",
    ["src/shop.rs"] = "use a;\n\n/// Sells\npub fn shop() {}\n\n#[cfg(test)]\nmod tests {\n    fn t() {}\n}\n",
  })
  local function reviewed()
    view.review:show_files(view.files, view.review.shown) -- as for new commits
    return vim.tbl_map(function(file) return file.reviewed end, view.files)
  end
  keys("\\x")
  eq({ reviewed(), #view.visible }, { { false, false, false }, 2 })
  -- Tests are a change of their own while they are closed: taking the mark away takes those too
  assert(vim.fn.search("shop.rs", "w") > 0)
  keys("r")
  eq(reviewed(), { false, false, true })
  keys("\\x")
  view:go_to_file(view.files[3])
  keys("r\\x")
  eq(reviewed(), { false, false, false })

  keys("\\m")
  local function has(text) return list_and_map():find(text, 1, true) ~= nil end
  wait("map", function() return has("shop::shop") end)
  assert(not has("note::n"), list_and_map())
  assert(view:go_to_line("src/note.rs", 1, 0, "// two two") and has("note::n"), list_and_map())
  keys("\\x\\x")
  assert(not has("note::n"), list_and_map())
  keys("\\x")
  assert(has("note::n"), list_and_map())
  keys("\\m")
  vim.opt.rtp:remove(site)
  done("real_code")
end)

test("r on a folder in the file list marks all files in it, also in its subfolders", function()
  local before, after = {}, {}
  for _, path in ipairs({ "a.lua", "src/b.lua", "src/deep/c.lua", "src/deep/d.lua", "src2/e.lua" }) do
    before[path], after[path] = "old\n", "new one\n"
  end
  local view = local_review("folder_marks", before, after)
  local function reviewed()
    return table.concat(vim.tbl_map(function(file) return file.reviewed and file.path:match("(%w)%.lua") or "" end, view.files))
  end
  local function on_folder(name)
    vim.api.nvim_set_current_win(view.win.files)
    for lnum, item in pairs(view.items) do
      if item.name == name then
        vim.api.nvim_win_set_cursor(0, { lnum, 0 })
      end
    end
    eq(line():find(name, 1, true) ~= nil, true)
  end
  messages = {}
  on_folder("deep/")
  keys("r")
  eq({ reviewed(), said("Reviewed: 2 files in src/deep/"), vim.trim(line()) }, { "cd", true, "▼ deep/" }) -- stays there
  on_folder("src/")
  keys("<CR>r") -- closed, and a part of it is reviewed: the rest too, but not src2
  eq({ reviewed(), said("Reviewed: 1 file in src/"), vim.trim(line()) }, { "bcd", true, "▶ src/" })
  eq({ view.folded["src/b.lua"], view.folded["src2/e.lua"] }, { "auto", nil })
  keys("r") -- all were: none is
  eq(reviewed(), "")
  keys("u") -- one step for all of them
  eq(reviewed(), "bcd")
  keys("u")
  eq(reviewed(), "cd")
  keys("<CR>")
  view:toggle_hide_reviewed()
  on_folder("src/")
  keys("r") -- the folder is gone: goes on with the next file
  eq({ reviewed(), vim.trim(line()) }, { "bcd", "▢ M e.lua" })
  view:toggle_hide_reviewed()
  done("folder_marks")
end)

test("M on the name of a file marks all files of its type", function()
  local before, after = {}, {}
  for _, path in ipairs({ "Makefile", "a.md", "b.rs", "docs/c.md", "docs/cmd", "e.rs" }) do
    before[path], after[path] = "old\n", "new one\n"
  end
  local view = local_review("type_marks", before, after)
  local function reviewed()
    return table.concat(vim.tbl_map(function(file) return file.reviewed and vim.fs.basename(file.path) .. " " or "" end, view.files))
  end
  local function on_file(name)
    vim.api.nvim_set_current_win(view.win.files)
    for lnum, item in pairs(view.items) do
      if item.file and vim.fs.basename(item.file.path) == name then
        vim.api.nvim_win_set_cursor(0, { lnum, 0 })
      end
    end
    eq(line():find(name, 1, true) ~= nil, true)
  end
  local function by_name(name)
    return vim.iter(view.files):find(function(file) return vim.fs.basename(file.path) == name end)
  end
  messages = {}
  on_file("a.md")
  keys("r")
  on_file("a.md")
  keys("M") -- one is reviewed: the others too, but not "cmd"
  local md = reviewed()
  eq({ #vim.split(vim.trim(md), " "), md:find("a.md", 1, true) ~= nil, md:find("c.md", 1, true) ~= nil }, { 2, true, true })
  eq(said("Reviewed: 1 file of type .md"), true)
  keys("M") -- all were: none is
  eq({ reviewed(), said("Not reviewed anymore: 2 files of type .md") }, { "", true })
  keys("u") -- one step for all of them
  eq(reviewed(), md)
  on_file("Makefile")
  keys("M") -- has no ending
  eq({ said("Reviewed: 1 file of type Makefile"), by_name("Makefile").reviewed }, { true, true })
  keys("u")

  vim.api.nvim_set_current_win(view.win.new)
  view:go_to_file(by_name("b.rs"))
  keys("M") -- in the code, on its name
  eq({ by_name("b.rs").reviewed, by_name("e.rs").reviewed }, { true, true })
  local at = view:file()
  eq(at.reviewed or false, false) -- went on to one that is still open
  done("type_marks")
end)

test("u takes back the last marks, one step for each key press", function()
  local function file(from)
    return numbered(60, { [10] = from, [40] = from .. " b" })
  end
  local before, after = {}, {}
  for _, name in ipairs({ "a", "b", "c" }) do
    before[name .. ".lua"], after[name .. ".lua"] = file("old_name(1)"), file("new_name(1, 2)")
  end
  local view = local_review("undo", before, after)
  local store = require("better-review.store")
  local id = view.review.id
  local function state()
    return { store.read(id), store.read(id, "reviewed").head, vim.tbl_map(function(f) return { f.reviewed, f.marked } end, view.files) }
  end
  for _, layout in ipairs({ function() end, view.toggle_one_column, view.toggle_one_file, view.toggle_hide_reviewed }) do
    layout(view)
    local steps = {}
    local pressed = { "gg/new_name<CR>M", "gg/new_name<CR>m", "m", "r", "ggr", "r", "ggr" }
    for _, key in ipairs(layout == view.toggle_hide_reviewed and vim.list_slice(pressed, 1, 4) or pressed) do -- then all are hidden
      local go, press = key:match("^(.*)(.)$")
      keys(go)
      table.insert(steps, { state(), view:row(), vim.fn.line("w0") })
      keys(press)
      assert(not vim.deep_equal(state()[1], steps[#steps][1][1]), key)
    end
    for i = #steps, 1, -1 do
      keys("u")
      eq(state(), steps[i][1])
      eq({ i, view:row().file.path, view:row().kind, view:row().new }, { i, steps[i][2].file.path, steps[i][2].kind, steps[i][2].new })
      eq({ i, vim.fn.line("w0") }, { i, steps[i][3] })
    end
    messages = {}
    keys("u")
    eq(said("No marks to take back"), true)
    layout(view)
  end
  keys("ggrrr")
  eq(#view.review.steps, 3)
  view.review:show_files(vim.list_slice(view.files), view.review.shown)
  local marked = state()
  messages = {}
  keys("u")
  eq({ said("No marks to take back"), vim.deep_equal(state(), marked) }, { true, true })
  done("undo_marks")
end)

test("S resets the review: all marks go, and u brings them back", function()
  local view = local_review("reset", { ["a.lua"] = "one\n", ["b.lua"] = "one\n" }, { ["a.lua"] = "two\n", ["b.lua"] = "two\n" })
  local store, id = require("better-review.store"), view.review.id
  local select, confirm, answer, offered = vim.ui.select, vim.fn.confirm, 2, nil
  vim.fn.confirm = function() return answer end
  vim.ui.select = function(items, _, cb)
    offered = vim.iter(items):find(function(item) return vim.startswith(item[1], "Reset") end)
    cb(offered)
  end
  local function reviewed() return vim.tbl_map(function(file) return file.reviewed end, view.files) end
  keys("S")
  eq(offered, nil) -- nothing to reset
  keys("ggrr")
  store.write(id, "reviewed", { head = "abc" }) -- as after an approval
  local marks = store.read(id)
  eq(reviewed(), { true, true })
  keys("S") -- No
  eq({ offered ~= nil, reviewed() }, { true, { true, true } })
  answer = 1
  keys("S")
  eq({ reviewed(), store.read(id), store.read(id, "reviewed"), view:file().path }, { { false, false }, {}, {}, "a.lua" })
  assert(list_text():find("reviewed: 0 of 2", 1, true), list_text())
  keys("u")
  eq({ reviewed(), store.read(id), store.read(id, "reviewed").head }, { { true, true }, marks, "abc" })
  assert(list_text():find("ALL 2 REVIEWED", 1, true), list_text())
  vim.ui.select, vim.fn.confirm = select, confirm
  done("reset_marks")
end)

test("warnings: what is found, and what is only moved or changed", function()
  for _, language in ipairs({ "rust", "python" }) do
    if not pcall(vim.treesitter.language.inspect, language) and not vim.treesitter.language.add(language) then
      return io.write("skipped, no parser for " .. language .. ": ")
    end
  end
  local risks = require("better-review.risks")
  local function file(path, old, new)
    return { path = path, old_path = path, status = "M", old_lines = diff.lines(old), new_lines = diff.lines(new),
      changes = vim.tbl_map(function(h)
        return { old = h[2] == 0 and h[1] + 1 or h[1], old_n = h[2], new = h[4] == 0 and h[3] + 1 or h[3], new_n = h[4] }
      end, vim.text.diff(old, new, { result_type = "indices" })) }
  end
  local function found(...)
    return vim.tbl_map(function(risk)
      return ("%s %s %d"):format(risk.text, risk.side, risk.line)
    end, risks.find({ ... }))
  end
  local function in_tests(text)
    return "#[cfg(test)]\nmod tests {\n" .. text .. "}\n"
  end
  local one = "#[test]\nfn adds() {\n    assert_eq!(1 + 1, 2);\n    assert!(ok());\n    x.unwrap();\n}\n"
  eq(found(file("src/a.rs", "fn a() {\n    b().unwrap();\n}\n", "fn a() {\n    if c {\n        b().unwrap();\n        // d.unwrap()\n        let s = \"e.unwrap()\";\n        f.lock().unwrap();\n        g.unwrap();\n    }\n}\n#[allow(dead_code)]\nfn z() { unsafe { k() } }\n")),
    { "new unwrap() new 7", "new allow() new 10", "new unsafe new 11" })
  eq(found(file("src/a.rs", "fn a() {\n    b().unwrap();\n}\n", "\n"), file("src/b.rs", "\n", "fn a() {\n    b().unwrap();\n}\n")), {})
  eq(found(file("src/a.rs", in_tests(one), in_tests(""))), { "test removed old 4" })
  eq(found(file("src/a.rs", in_tests(one), in_tests("")), file("src/b.rs", "\n", in_tests(one))), {})
  eq(found(file("src/a.rs", in_tests(one), in_tests((one:gsub("adds", "sums"))))), {})
  eq(found(file("src/a.rs", in_tests(one), in_tests((one:gsub("#%[test%]", "%0\n#[ignore]"))))), { "test turned off new 4" })
  eq(found(file("src/a.rs", in_tests(one), in_tests((one:gsub("    assert!.-\n", "    y.unwrap();\n"))))), { "check removed old 6" })
  eq(found(file("src/a.rs", in_tests(one), in_tests((one:gsub("ok%(%)", "fine()"))))), {})
  eq(found(file("src/a.rs", in_tests(one), in_tests((one:gsub("    assert.*;\n", "    for x in y {\n        assert!(x);\n    }\n"))))), {})
  local two = "def test_a():\n    assert f()\n    assert g()\n"
  eq(found(file("tests/test_a.py", two, "@pytest.mark.skip\n" .. two:gsub("    assert g.-\n", ""))), { "test turned off new 1", "check removed old 3" })
  eq(found(file("a.py", two, "s = 'x # noqa'\nimport b  # noqa: F401\n")), { "new # noqa new 2" }) -- no test file
end)

test("warnings: the lines in the file list, and the way to the places", function()
  local risks = require("better-review.risks")
  local before = { ["a.lua"] = numbered(40, { [20] = "test_one" }), ["b_test.lua"] = numbered(20), ["c.lua"] = numbered(20) }
  local after = { ["a.lua"] = numbered(40, { [20] = "x" }), ["b_test.lua"] = numbered(20, { [9] = "danger!" }), ["c.lua"] = numbered(20, { [5] = "danger!", [15] = "y" }) }
  local view = local_review("warnings", before, after)
  local find, calls = risks.find, 0
  risks.find = function(files) -- there may be no parsers here
    calls = calls + 1
    return {
      { kind = "removed", file = files[1], side = "old", line = 20, text = "test removed" },
      { kind = "crash", file = files[2], side = "new", line = 9, text = "new unwrap()" },
      { kind = "crash", file = files[3], side = "new", line = 5, text = "new panic!" },
    }
  end
  view.risks_of = nil -- it asks again
  vim.g.review_fold_tests = true
  view:show(view.files)
  view.folded = { ["b_test.lua"] = "auto" }
  view:render()
  local function top()
    return vim.tbl_filter(function(l) return l:find("^!") end, vim.tbl_map(vim.trim, vim.split(list_text(), "\n")))
  end
  local function at()
    local row = view:row()
    return { row.file.path, row.kind, row.risk }
  end
  for _, layout in ipairs({ function() end, view.toggle_one_column, view.toggle_one_file }) do
    layout(view)
    view.folded["b_test.lua"], view.only = "auto", "a.lua"
    view:render()
    eq(top(), { "! 1 test removed", "! 2 new unwrap() / panic!" })
    assert(list_text():find("M a.lua !\n", 1, true), list_text())
    keys("gg]w")
    eq(at(), { "a.lua", "line", "test removed" })
    keys("]w")
    eq(at(), { "b_test.lua", "line", "new unwrap()" })
    keys("]w")
    eq(at(), { "c.lua", "line", "new panic!" })
    view.folded["b_test.lua"] = "auto"
    view:render()
    keys("[w")
    eq(at(), { "b_test.lua", "line", "new unwrap()" })
    keys("[w")
    eq(at(), { "a.lua", "line", "test removed" })
    view.folded["b_test.lua"] = "auto"
    view:render()
    vim.api.nvim_set_current_win(view.win.files)
    keys("gg/! 2 new<CR><CR>")
    eq(at(), { "b_test.lua", "line", "new unwrap()" })
    keys("]w]w") -- goes on at the top
    eq(at(), { "a.lua", "line", "test removed" })
    keys("[w")
    eq(at(), { "c.lua", "line", "new panic!" })
    vim.cmd("redraw")
    layout(view)
  end
  keys("[wmgg]w]w") -- reviewed: the change is closed to one line
  eq(at(), { "b_test.lua", "line", "new unwrap()" })
  eq(calls, 1)
  risks.find = find
  vim.g.review_fold_tests = nil
  done("risk_warnings")
end)

test(":Review file: whole files, with comments that stay until they are taken out", function()
  local dir, drafts, store = vim.uv.fs_realpath(temp) .. "/whole", require("better-review.drafts"), require("better-review.store")
  local id = "files:" .. dir
  local function has(text) return vim.fn.search("\\V" .. text, "nw") > 0 end
  local function comment(text)
    keys("c")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
    keys("<CR>")
  end
  vim.fn.mkdir(dir)
  vim.cmd.cd(dir)
  messages = {}
  vim.cmd("Review file")
  assert(said("not a git checkout"))
  sh(dir, "git", "init", "-qb", "main") -- also without any commit
  vim.cmd("Review file")
  assert(said("Open a file first"))
  write(dir .. "/a/one.lua", numbered(60))
  write(dir .. "/a/two_test.lua", "local two = 2\n")
  write(dir .. "/logo.png", "\0\1")
  vim.g.review_fold_tests, vim.g.review_ignore_space = true, true

  -- The file and line the cursor is on, all of it, in one column
  vim.cmd.edit(dir .. "/a/one.lua")
  vim.cmd("40")
  vim.cmd("Review file")
  local _, view = debug.getupvalue(vim.fn.maparg("gd", "n", false, true).callback, 2)
  eq({ line(), view.whole, view.one_column, view.win.old }, { "line 40", true, true, nil })
  eq({ has("line 1\\$"), has("line 60"), has("hidden") }, { true, true, false })
  eq(vim.iter(view.rows):any(function(row) return row.change end), false)
  for _, key in ipairs({ ")", "zs", "m", "D", "R" }) do
    messages = {}
    keys(key)
    assert(said("there are no changes"), key)
  end

  -- Another one from its own buffer: it is added. A test does not start closed.
  vim.cmd.edit(dir .. "/a/two_test.lua")
  vim.cmd("Review file")
  eq({ line(), #view.files }, { "local two = 2", 2 })
  assert(list_text():find("▢ one.lua", 1, true) and list_text():find("▢ two_test.lua", 1, true), list_text())

  -- Or picked in there; one that is in it already is only shown
  local ui_select, offered = vim.ui.select, nil
  local function pick(name)
    vim.ui.select = function(items, _, cb)
      offered = items
      cb(name)
    end
    keys("\\a")
    vim.ui.select = ui_select
  end
  pick("logo.png")
  eq({ offered, #view.files, view:file().path }, { { "a/one.lua", "a/two_test.lua", "logo.png" }, 3, "logo.png" })
  assert(has("No text to show"))
  pick("a/one.lua")
  eq({ #view.files, view:file().path }, { 3, "a/one.lua" })

  -- Comments are saved, and an agent hears that they are not about a change
  vim.fn.search("^line 7$")
  keys("V2j")
  comment("why three?")
  assert(has("why three?") and list_text():find("one.lua (1)", 1, true), list_text())
  local agents, told = require("better-review.agents"), nil
  local tell = agents.tell
  agents.tell = function(_, _, text) told = text end
  vim.ui.select = function(items, opts, cb)
    eq(vim.tbl_map(opts.format_item, items), { "Tell an agent", "Start over: delete all comments, take out all files" })
    cb(items[1])
  end
  keys("S")
  agents.tell, vim.ui.select = tell, ui_select
  for _, part in ipairs({ "not about a change", "a/one.lua:7-9", "Code: `line 9`", "why three?", "answer.lua" }) do
    assert(told:find(part, 1, true), part .. "\n" .. told)
  end
  local draft = drafts.all(id)[1]
  assert(drafts.answer(drafts.file(id), draft.id, "because of it"))
  wait("the answer", function() return has("because of it") end)

  -- A question says that too
  write(temp .. "/bin/claude", ("#!/bin/sh\ncat > %s/ask.in; echo '{\"type\":\"result\",\"result\":\"All fine\",\"session_id\":\"s\"}'\n"):format(temp), true)
  local chat = require("better-review.chat")
  for keys_, parts in pairs({ ["gg/^line 7$<CR>Vja"] = { "My question is about a/one.lua:7-8", "```\nline 7\nline 8\n```" }, ["gg/^line 7$<CR>a"] = { "- a/one.lua\n- a/two_test.lua" } }) do
    keys(keys_)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "why?" })
    keys("<CR>")
    wait("answer", function() return table.concat(vim.api.nvim_buf_get_lines(view.buf.chat, 0, -1, false), "\n"):find("All fine", 1, true) end)
    local prompt = table.concat(vim.fn.readfile(temp .. "/ask.in"), "\n")
    for _, part in ipairs(vim.list_extend(parts, { "not a change of it", "why?" })) do
      assert(prompt:find(part, 1, true), part .. "\n" .. prompt)
    end
    chat.clear(id)
    view.review:watch_chat()
    view:render_chat()
  end
  keys("\\i")
  os.remove(temp .. "/bin/claude")

  -- What an agent changes shows up, the comment moves along; r folds a file
  write(dir .. "/a/one.lua", "new top\n" .. numbered(60))
  vim.cmd("Review file")
  assert(has("new top"))
  eq(view.threads[1].line, 10)
  vim.fn.search("^new top$")
  keys("r")
  assert(has("▶ a/one.lua ✓ · 61 lines · 1 comment") or list_text():find("✓ one.lua", 1, true), list_text())
  keys("q")

  -- The pile is still there later, also after :restart
  vim.cmd.enew()
  vim.g.ReviewOpen = "whole:" .. vim.uri_from_fname(dir)
  require("better-review").reopen()
  _, view = debug.getupvalue(vim.fn.maparg("gd", "n", false, true).callback, 2)
  eq({ #view.files, #view.threads }, { 3, 1 })

  -- Taking one out asks first if there are comments
  local confirm, asked, answer = vim.fn.confirm, 0, 2
  vim.fn.confirm = function() asked = asked + 1 return answer end
  view:go_to_file(view.files[1])
  keys("\\d")
  eq({ asked, #view.files }, { 1, 3 })
  answer = 1
  keys("\\d")
  eq({ asked, #view.files, #drafts.all(id), view:file().path }, { 2, 2, 0, "a/two_test.lua" })
  keys("\\d")
  eq({ asked, #view.files, view:file().path }, { 2, 1, "logo.png" })
  os.remove(dir .. "/logo.png")
  vim.cmd("Review file")
  assert(has("This file is gone"))
  vim.ui.select = function(items, _, cb) cb(items[#items]) end
  keys("S")
  vim.fn.confirm, vim.ui.select = confirm, ui_select
  eq({ #view.files, store.read(id, "files") }, { 0, {} })
  assert(has("No files here"))
  keys("q")
  vim.g.review_fold_tests, vim.g.review_ignore_space = nil, false
  vim.cmd.cd(repo)
end)

test("colors: pale ones of a light theme get darker, those of a dark theme stay", function()
  local colors = require("better-review.colors")
  local function with(background, normal, warn)
    vim.cmd("hi clear")
    vim.o.background = background
    vim.api.nvim_set_hl(0, "Normal", normal)
    vim.api.nvim_set_hl(0, "DiagnosticWarn", { fg = warn })
    colors.setup()
    return vim.api.nvim_get_hl(0, { name = "ReviewYellow" }).fg, vim.api.nvim_get_hl(0, { name = "ReviewBadge" }).bg
  end
  local before = vim.o.background
  eq({ with("dark", { fg = 0xabb2bf, bg = 0x1e2127 }, 0xe5c07b) }, { 0xe5c07b, 0xe5c07b })
  local yellow, badge = with("light", { fg = 0x000000, bg = 0xffffff }, 0xffa500)
  eq({ yellow, badge }, { 0xb37300, 0xb37300 })
  vim.cmd("hi clear")
  vim.o.background = before
  colors.setup()
end)

test("only reads from GitLab, but for sending, changing, deleting and resolving comments, draft or ready, new pipelines, closing, merging and approving", function()
  for _, call in ipairs(vim.fn.readfile(temp .. "/glab.log")) do
    local project = "api projects/acme%2fweb%2fshop/merge_requests"
    local put = call:match("^(.-) %-X PUT")
    local posted = call:match("^(.-) %-X POST")
    assert(call == "api user" or call:match("^(.-) %-X DELETE") == project .. "/5/discussions/t1/notes/1" or put == project .. "/5/discussions/t1/notes/1" or put == project .. "/5/discussions/t1" or put == project .. "/5/merge" or put == project .. "/5" or posted == project .. "/5/discussions" or posted == project .. "/5/discussions/t1/notes" or posted == project .. "/5/approve" or posted == project .. "/5/pipelines" or posted == project .. "/5/cancel_merge_when_pipeline_succeeds"
      or call:match("^api projects/acme%%2ffont/merge_requests/1$") or call:match("^api projects/acme%%2ffont/merge_requests/1/discussions%?per_page=100&page=1$") -- in the list of all projects
      or vim.startswith(call, "api projects/acme%2") and call:find("/merge_requests?state=opened&", 1, true) and vim.endswith(call, "&with_merge_status_recheck=true")
      or call:match("/merge_requests/3[0-3]$") or call:match("/merge_requests/3[0-3]/discussions%?per_page=100&page=1$") -- those in a stack
      or call == project .. "/6" or call == project .. "/6/discussions?per_page=100&page=1" -- the one after a rebase
      or call == project .. "/5" or call == project .. "/5/discussions?per_page=100&page=1" or vim.startswith(call, "api graphql -f query=query(")
      or vim.startswith(call, "api graphql -f query=mutation(") and (call:find("mergeRequestSetDraft", 1, true) or call:find("jobPlay", 1, true)), call)
  end
end)

local failed = 0
for _, t in ipairs(tests) do
  local ok, err = xpcall(t[2], debug.traceback)
  failed = failed + (ok and 0 or 1)
  io.write("\n", ok and "ok    " or "FAIL  ", t[1], ok and "" or "\n" .. err)
end
vim.fn.delete(temp, "rf")
io.write(("\n%d tests, %d failed\n"):format(#tests, failed))
os.exit(failed == 0 and 0 or 1)
