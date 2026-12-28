-- nvim --clean --headless -l chapters_main.lua <json>: lets Claude sort merge requests into chapters while nobody has them open; see M.start in
-- chapters.lua. It is its own nvim, as the one with the overview may be a popup that closes.
vim.opt.rtp:prepend(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))))
local job = vim.json.decode(arg[1])
for name, value in pairs(job.settings) do
  vim.g["review_" .. name] = value
end
local chapters, git, store = require("better-review.chapters"), require("better-review.git"), require("better-review.store")
local AT_ONCE = 3
local running, todo = 0, job.list
for _, one in ipairs(todo) do
  chapters.set_reading(one.id, { pid = vim.uv.os_getpid() })
end

---@param cb fun(err: string?, saved: table?)
local function read(one, cb)
  local repo, forge = one.repo, require("better-review.forge")(one.repo)
  local function step(fn)
    return function(err, result)
      if err then
        return cb(err)
      end
      fn(result)
    end
  end
  forge.mr(repo, one.iid, step(function(mr)
    git.ensure(repo, forge, one.iid, { mr.base, mr.head }, step(function()
      git.diff(repo.root, mr.base, mr.head, step(function(files)
        if #files == 0 then
          return cb("No changes")
        end
        -- Not a worktree: the user did not ask for one, and the branch may be gone
        local folder = vim.fn.tempname()
        vim.fn.mkdir(folder, "p")
        vim.system({ "sh", "-c", 'git archive -o "$2.tar" "$1" && tar -xf "$2.tar" -C "$2"', "sh", mr.head, folder }, { cwd = repo.root }, vim.schedule_wrap(function(result)
          vim.fn.delete(folder .. ".tar")
          local function done(err, saved)
            vim.fn.delete(folder, "rf")
            if saved then
              saved.head = mr.head
            end
            cb(err, saved)
          end
          if result.code ~= 0 then
            return done(vim.trim(result.stderr))
          end
          chapters.ask(folder, ("%s%d %s"):format(forge.sign, one.iid, mr.title), files, mr.description, done)
        end))
      end))
    end))
  end))
end

local function next_one()
  while running < AT_ONCE and #todo > 0 do
    local one = table.remove(todo, 1)
    running = running + 1
    read(one, vim.schedule_wrap(function(err, saved)
      if saved then
        saved.on = true
        store.write(one.id, "chapters", saved)
      end
      chapters.set_reading(one.id, err and { err = err } or nil)
      running = running - 1
      next_one()
    end))
  end
end
next_one()
while running > 0 do
  vim.wait(1000, function() return running == 0 end, 50)
end
os.exit(0)
