# review.nvim

Review GitLab merge requests in Neovim **with LSP support**: go to definition works right in the diff, with the language servers you already use. All changes are in one long scroll, side by side or in one column, like in [tuicr](https://github.com/agavra/tuicr).

![The list of merge requests with what is ready to merge and what is reviewed, then one of them: next change, file reviewed, next file, one column](https://github.com/user-attachments/assets/a657b8e4-c902-4a88-99cb-e86134e27131)

The list says what is ready to merge, and what you have reviewed. The project in these recordings is made up, waiting is cut short, and the yellow captions are only there.

What comes later is in [FEATURES.md](FEATURES.md). Only GitLab is supported for now. GitHub support can be added if there is a need for it, pull requests are welcome.

## LSP support

![Go to definition on a function from the merge request jumps to it in the review; on one from another file it opens a floating window](https://github.com/user-attachments/assets/58ada0c7-2d2c-4104-a25b-492af1412db5)

`gd` on a name goes to its definition, `Ctrl-o` comes back:

- **The file is in the merge request**: you jump to that line in the review.
- **The file is not in the merge request**: it opens in a floating window over the review, also if it is from a library. `gd` and `Ctrl-o` work in there too. `Enter` opens it as a normal file, with everything else your language server can do, like hover and references.

There is nothing to set up here: it asks the language servers of your own config. They see the whole project and not only the diff, because they run on a real checkout of the merge request.

## Comments

![In a review: a comment on three lines, an answer to another one, which is then resolved, both are sent to GitLab, and the merge request is approved](https://github.com/user-attachments/assets/3f1c64e5-5041-47fe-b317-4613642bd73a)

A comment is posted on GitLab right away, or, in a review (`R`), kept here until you send them all together (`S`).

## Features

- Pick from the open merge requests, or open one by number or link
- Review your local changes, before there is a merge request (`:Review local`)
- All files in one long scroll, side by side (both halves always move together) or in one column
- The description of the merge request in a floating window (`D`), or also on top: headings, lists, code and links are readable
- Syntax colors from treesitter, changed words stand out
- One line above each file, over both halves, with its path and `[M]` changed, `[A]` new, `[D]` deleted, `[R]` renamed
- File list with folders; click a file to go to it
- Next and previous file or change, always landing at the same place on the screen
- Show only some of the commits: pick them in a box above the code, or step through them one by one
- Mark files as reviewed: they fold up, and stay marked until new commits change them
- Hide the reviewed files (`\r`), or go to the next one that is not (`]u`)
- Go to a file by some letters of its name (`:Review files`)
- Write comments on one or more lines and answer others; post each one at once, or start a review and send them together
- Hand your comments to a Claude Code session that is running: it fixes the code and answers below them (`S`)
- Ask Claude about the selected lines, the answer comes in a floating window (`V`, then `a`)
- Approve
- See the comments on GitLab below their lines; resolved ones are one line. `(2)` in the file list: two open ones
- Only one file at a time (`\o`), if the long scroll is too much
- Reviewed files with open threads stay open, also when you open the review again
- Close a file to one line (`za`); it still says how many changed lines and comments are in there. Generated files start closed
- Unfold hidden lines, or the whole file; unfolded code is grey
- Adaptive scrolling: short jumps are animated, long ones are not
- [LSP support](#lsp-support): go to definition, in the merge request and outside of it
- Shows only the commits that are new since your last review, and goes back to the line where you stopped
- Comes back after `:restart`
- [All keys can be changed](#change-the-keys)

## Install

With lazy.nvim:

```lua
return {
  "chikko80/review.nvim",
  cmd = "Review",
  event = "SessionLoadPost", -- to come back after :restart
  keys = { { "<leader>gr", "<cmd>Review<cr>", desc = "Review merge request" } },
}
```

## Try it without installing

Clone this repo, go to a checkout of your project, start nvim with your own config plus the clone, and open a merge request:

```sh
git clone https://github.com/chikko80/review.nvim ~/review.nvim
nvim -c 'set rtp+=~/review.nvim | runtime plugin/review.lua'
```

```vim
:Review
:Review 90
:Review https://gitlab.com/group/project/-/merge_requests/90
:Review local
:Review files
```

`:Review` alone lists the open merge requests (the 100 last changed) to pick from. `:Review files`, inside a review, lists its files: type some letters of one to go there, also if it is closed or hidden.

There is no key for that. This makes one find files as usual, and those of the review inside of one:

```lua
{ "<leader>p", function() return require("review").files() or Snacks.picker.files() end, desc = "Find file" },
```

A link also works from another project, if the linked one is checked out next to it.

(`--cmd 'set rtp^=...'` does not work with LazyVim: it resets the runtime path.)

## Local changes

![Local changes with a comment on all of them, one on a file, and the list of both](https://github.com/user-attachments/assets/f10de05b-207d-4aec-9f6c-bf095bc7b9a1)

`C` comments on everything, `c` on the name of a file comments on that file, `A` lists the comments.

`:Review local` shows what the checkout you are in has that the default branch has not: your commits, what is not committed, and new files (ignored ones not). It needs no GitLab, and no remote.

- It compares with the commit where your branch left the default branch: `origin/HEAD`, or else `origin/main`, `origin/master`, `main` or `master`. The file list says which. On the default branch itself you see what is not pushed.
- Files count as they are on disk: save them first. Coming back to the terminal tab with the review (if it tells nvim about that), or `:Review local` again, looks for changes. Your line stays where it is, and nothing happens while you write a comment.
- After `S` gave your comments to an agent, only what changed since is shown (`new since you told an agent`), committed or not, also in a later nvim. Your comments on lines that were changed are on the left, where those lines are. `gc`, then `a` shows everything again. It counts from what was on screen when you told the agent the last time. If that is gone, for example after a rebase, you see everything. `vim.g.review_only_new = false` turns this off.
- In the box with the commits, the first line is what is not committed.
- `r` marks belong to the content, so a file stays reviewed when you commit it, and not when it changes.
- `c` writes comments that stay on this computer, one list per folder and branch. `S` gives them to an agent or deletes them all, `x` resolves one, see [Agents](#agents). Sending, approving and the description need a merge request, and say so.
- `gd` works right in your checkout.
- The repository is only read: no file, branch, or staged change is touched. What is not committed goes into a temporary folder that is gone when you close nvim. Only when you tell an agent, it is kept in `~/.local/state/nvim/review.nvim/states`, readable by you alone: the last 10 times, and nothing over 20 MB.

## Agents

![A comment is given to a Claude Code session, its answer appears below the comment next to the new changes, and the comment is resolved](https://github.com/user-attachments/assets/e6fb83a6-8346-421d-9c71-e0333597e89c)

`S` hands your open comments to a [Claude Code](https://claude.com/claude-code) session that is already running in a tab of the Rex terminal. In a merge request there are three ways:

- **Keep them here, tell an agent**: nothing goes to GitLab. The agent answers below your comments, only you see that.
- **Post them to GitLab, tell an agent**: the agent is told about those that GitLab took, and answers there. It posts with your login, so its answers start with `CLAUDE: `.
- **Post them to GitLab**: no agent.

If comments of yours are open on GitLab already, `S` can also tell an agent about those. For local changes there is only the first way.

Then you pick the session. Those in the folder of the review come first, then those in other folders of the repository. It gets one line that names a file with the instructions: fix or answer every comment, push the fixes if it is a merge request, never resolve anything. That is up to you, with `x`.

- Only an idle session gets the message: anywhere else the text could answer a question of Claude's. If something is typed in its prompt already, the line is put behind it and not sent, and you are told.
- If it does not work, your comments are still there.
- Comments that are only here work like those on GitLab: `c` or `a` answers, `x` resolves and opens again. Only open ones are given to an agent the next time. Its answers show up by themselves. If you post a comment later, what you added below it goes along, the answers of agents do not.
- The agent answers a local comment with `nvim --clean --headless -l answer.lua …` from this plugin. Allow that command in Claude Code if it asks each time.

![A question about four selected lines, and Claude's answer in a floating window](https://github.com/user-attachments/assets/5d4cea25-d3e2-481e-8cbc-e48370350aaa)

`V`, then `a` asks Claude something about the selected lines. That is a new `claude -p` each time, in the folder of the review. It can only read files in there, and uses no settings, hooks or plugins, also none of the project. Closing the window stops it.

## What happens on open

- The diff comes from local git. The first time, `glab` is asked for the commits, which takes about a second. After that they are remembered, so the diff is there at once and GitLab is only asked whether something changed.
- Missing commits are downloaded without changing any branch.
- In the background, the folder for `gd` is prepared: a worktree that is at the merge request's commit, or else a new one from `wt switch mr:<number>`. The file list shows how that goes. An existing folder is never updated by the plugin; if it is on another commit, you get a warning.
- The language server starts at the first `gd`, not on open.

## Keys

They only exist inside the review. Everything else is normal vim: moving, `/`, visual mode, yank. All of them [can be changed](#change-the-keys).

The recordings on this page were made with other keys for some things, like `)` and `}`. What counts is this table.

The defaults are the ones known from vim, diffview.nvim, octo.nvim and other review plugins, where there is one. Those that switch how the review looks start with `<localleader>`, which is `\` if you have not set it. The code cannot be edited here, so keys like `c`, `r` or `x` are free.

| Key | Name | |
|---|---|---|
| `]f` `[f` | `next_file` `prev_file` | next, previous file |
| `]u` `[u` | `next_unreviewed` `prev_unreviewed` | next, previous file that is not reviewed |
| `]c` `[c` | `next_change` `prev_change` | next, previous change |
| `]t` `[t` | `next_comment` `prev_comment` | next, previous comment, also in a closed file: that one opens. A bracket next to the line numbers shows which lines a comment on several lines is about |
| `]g` `[g` | `next_commit` `prev_commit` | only the next (newer), previous commit; after the last one all are shown again |
| `Enter` | `open` | whole file, or only its changes; on the name of a reviewed or generated file: open or close it; on a "lines hidden" row: show that part; on a comment or a long description: open or close it; in the file list: go to the file, open or close the folder (a mouse click does the same) |
| `za` | `fold` | close the file to one line, or open it; also in the file list and on the description |
| `r` | `reviewed` | the file is reviewed: folds it, but not if it has an open thread, and goes to the next one that is not; again: not reviewed |
| `c` | `comment` | write a comment on this line or the selected ones; on a comment of yours: change it (if it is on GitLab, it is changed there right away); on another one: answer it. `Enter` posts it on GitLab, or in a review keeps it here, `Shift-Enter` makes a new line, `Esc` closes the window and drops the text. On the name of a file, also in the file list: write one on the whole file |
| `C` | `comment_all` | comment on the whole merge request, or on all local changes. It is shown above the first file |
| `a` | `answer` | answer a comment, also your own |
| `a` with lines selected | `ask` | ask Claude about them. So `ap` and the like do not work in visual mode, unless you change this key |
| `dd` | `delete_comment` | delete your comment, also if it is on GitLab; asks first, `Enter` is yes |
| `x` | `resolve` | the comment is resolved, on GitLab too if it is there: folds it to one line; again: open. Resolved ones are folded when you open a review |
| `A` | `list_comments` | list of all comments, open ones first. Type to filter, for example `open`, a name or a file; `Enter` goes to the comment and opens what is closed. If it is not in the commits you picked, all are shown again |
| `R` | `start_review` | start a review: your comments wait on this computer, a yellow badge says how many, and the frame is yellow. What GitLab does not take stays, to try again. Again: end it. It stays on when you close nvim |
| `S` | `send` | menu: give your comments to an agent, post them to GitLab, or both; approve; delete them |
| `gd` | `definition` | go to definition. If the merge request does not change that file, it is shown in a floating window: `gd` and `Ctrl-o` work in there too, `Enter` opens it as a normal file, `q` or `Esc` closes it |
| `Ctrl-o` | `back` | back, also from a definition |
| `D` | `description` | the whole description in a floating window, as one text to search and copy; `D`, `q` or `Esc` closes it |
| `gc` | `commits` | go to the box with the commits (`Tab` gets there too) |
| `\c` | `toggle_commits` | show or hide that box; remembered |
| `\s` | `toggle_one_column` | side by side, or one column: removed lines above the added ones, with the old and the new line number; remembered |
| `\o` | `toggle_one_file` | only this file, or all files in one long scroll; remembered. `]f` `[f` and the file list show another file, and the jumps to changes and comments go on in the next one. Comments on the whole merge request are above the first file |
| `\r` | `toggle_reviewed_files` | hide reviewed files, or show them again; remembered. The file list says how many are hidden. One with an open thread stays, and one that `gd`, `Ctrl-o` or `:Review files` leads to comes back until you mark it again |
| `\w` | `toggle_spaces` | ignore changes of spaces and tabs, like `git diff -w`, or show them; the top line says "spaces ignored"; remembered |
| `\g` | `toggle_grey` | unfolded code: grey, or normal syntax colors; remembered |
| `Tab` | `switch_window` | file list, old half, new half (in one column: file list, code) |
| `q` | `close` | close |
| `g?` | `help` | help, with your keys |

In the box with the commits (there is one if the merge request has at least two; `✓` are the ones shown):

| Key | Name | |
|---|---|---|
| `Space` | `commit_toggle` | add or remove a commit. They are always in a row: what is in between comes along, and removing one in the middle removes the older ones too. If all are shown, it takes only this one. With several selected (`V`): only those |
| `Enter` | `commit_only` | only this commit |
| `a` | `commit_all` | all commits |
| `Esc` or `Ctrl-o` | `commit_leave` | back to the code |

In the list of merge requests, with the picker of snacks.nvim (more about it [below](#can-it-be-merged)):

| Key | Name | |
|---|---|---|
| `Ctrl-d` | `list_hide_drafts` | hide the drafts, or show them again |
| `Ctrl-Shift-d` | `list_draft` | ready, or a draft again |
| `Ctrl-Shift-m` | `list_merge` | merge |

### Change the keys

With the names from above: one key, several, or `false` for none. What you leave out keeps its default. Set it before opening a review.

```lua
vim.g.review_keys = {
  next_file = "}",
  prev_file = "{",
  next_change = { ")", "]c" },
  toggle_one_column = "<leader>us",
  ask = false,
}
```

If your key is the default of something else, yours wins, and the other one needs a new key. The help and the hints show your keys. Fixed are only `Esc` in floating windows, `Enter` in the one of `gd`, and `Enter` and `Shift-Enter` where you write a comment.

## Settings

Set them before opening a review, in LazyVim for example in `lua/config/options.lua`.

| Setting | Default | |
|---|---|---|
| `vim.g.review_keys` | not set | Your own keys, see [Change the keys](#change-the-keys). |
| `vim.g.review_adaptive_scrolling` | `true` | A jump scrolls to a target less than one screen away, and lands at once on anything further. Needs an nvim that animates scrolling (LazyVim does). `false`: always land at once. |
| `vim.g.review_only_new` | `true` | If there are commits since your last review, only those are shown when you open it (`gc`, then `a` shows all). In local changes: what changed since you told an agent. `false`: always all. |
| `vim.g.review_notify` | `true` | Everything that changes something on GitLab (comments, resolving, approving, draft, merging) says so while it is on its way, and then that it worked or why not; with snacks.nvim's notifier in one box that changes: blue, then green or red. `false`: only errors, and sending a review, approving and merging. |
| `vim.g.review_grey_unfolded` | `true` | Lines unfolded with `Enter` are grey. `false`: normal syntax colors. `\g` switches it, and from then on its last choice counts. |
| `vim.g.review_one_file` | `false` | `true`: reviews show one file at a time. `\o` switches it, and from then on its last choice counts. |
| `vim.g.review_hide_reviewed` | `false` | `true`: reviewed files are not shown. `\r` switches it, and from then on its last choice counts. |
| `vim.g.review_one_column` | `false` | `true`: reviews open in one column. `\s` switches it, and from then on its last choice counts. |
| `vim.g.review_description_on_top` | `false` | `true`: the description of the merge request is also above the first file. `D` shows it either way |
| `vim.g.review_ignore_space` | `true` | `false`: lines that differ only in spaces and tabs are shown as changed. `\w` switches it, and from then on its last choice counts. |
| `vim.g.review_comment_style` | `"tuicr"` | How comments look. `"tuicr"`: open to the right, hanging on their line. `"box"`: closed all around, as wide as the text, on a light background. `:Review <number>` again shows a change of it. |
| `vim.g.review_claude_config` | not set | The config folder of Claude Code (`CLAUDE_CONFIG_DIR`) for questions with `a`, for example `"~/.claude-work"`. It decides which login is used. Not set: the one nvim was started with. Sessions are found in `~/.claude` and all `~/.claude-*`. |
| `vim.g.review_own_tab` | `false` | `true`: the review opens in its own tab page and not like a file: `gt` switches to the code and back, `Enter` in the window of `gd` opens another tab page, and it is not in winbuf.nvim's row. |

Colors can be set too, see [Colors](#colors).

By default the review behaves like a file: it opens in the current window, `:buffer` or `Ctrl-o` leave it and come back to the same place, and a split puts a file next to it. The file list and the old half follow the window with the new half.

With [our fork of winbuf.nvim](https://github.com/chikko80/winbuf.nvim) it is also in the row of files of its split, and its keys to switch, move and close files work on the review.

`:restart` brings a review back if `'sessionoptions'` contains `globals` (LazyVim sets that).

Opening a review again goes back to the line where you closed it, but what you opened or closed by hand is as at first. If that line is gone, it goes to the closest one.

### Since your last review

![A merge request opens with only the two commits that are new, then all of them, then one commit at a time](https://github.com/user-attachments/assets/64d94aef-6c25-477c-b49c-eb6aae676295)

Your last review is the last time you were done: all files were marked (`r`), or you approved. Looking, marking only some files, or sending comments does not count. If there are commits after it, a review opens with only those, at their top, and says so; `· seen` is behind the others in the box. If the commits of your last review are gone, for example after a rebase, all are shown.

It counts for all commits up to the newest one shown then. With only some commits shown it counts only if you have reviewed everything before them. An approval counts for all.

### Can it be merged?

Above the file list, `merge:` says `✓ ready`, or what is in the way: draft, conflicts, the pipeline, a missing approval, open threads. Open threads are always listed, also if the project allows merging with them. It is only shown, it blocks nothing, and has nothing to do with what you reviewed. It is asked for when the review opens; only the open threads change along with `x`.

The list of open merge requests (`:Review`) shows the same, and `✓ reviewed`, `● new commits` (since your last review) or `○ to review`. Type the words to filter it: with the picker of snacks.nvim, `ready` shows what can be merged, `to review` what you have not reviewed, `ready reviewed` both at once, `!draft` hides drafts.

With that picker there are three keys in the list: `Ctrl-d` hides the drafts, or shows them again (remembered, `vim.g.review_hide_drafts`), and `Ctrl-Shift-d` makes the merge request under the cursor ready on GitLab, or a draft again; it asks first, `Enter` is yes. `Ctrl-Shift-m` merges it, if it says `✓ ready`; it asks first, says if you have not reviewed all of it, and here `Enter` is no. Then GitLab is asked once more whether it is still ready and has no new commits. Whether commits are squashed and the branch is deleted is what is set in the merge request.

The terminal has to tell `Ctrl-Shift-d` from `Ctrl-d` (kitty keyboard protocol), else both hide the drafts, and `Ctrl-Shift-m` is `Enter`.

## Known limits

- `/` searches the shown text of the half the cursor is in. Hidden lines are not searched (`Enter` shows them), closed files neither (`za` opens them), and removed text is in the left half (`Tab`), or in one column (`\s`) in the same window. With only one file shown (`\o`), it finds only what is in that one.
- `Tab` is taken, so `Ctrl-i` does not work inside the review, unless you change `switch_window`.
- Yanking over several rows also takes the empty rows that keep both halves aligned.
- Reviewed marks are kept on this computer only (in `stdpath("state")`), GitLab does not know them.
- Comments that are not sent are kept on this computer too, and follow their line to newer commits. If the line is gone, they are shown at the top of the file, and sent for the version they were written on.
- With only some commits shown, comments on lines that are not in them are left out, the file list says how many. A comment written there is sent for these commits, and GitLab moves it to its place in the whole merge request. If a later commit changed that line, it is shown at the top of the file, "on an older version".
- A file marked as reviewed in some commits is not reviewed as a whole, unless the other commits do not touch it.
- What was merged into the branch is one commit in the box. Shown alone, it has everything that came in with it.
- With the description on top, side by side it goes over both halves, so `/` and copying see only the half they are in; in the floating window (`D`) they see all of it. Tables in it are shown as they are written, pictures as a link (`gx` opens links). It cannot be changed or commented here.
- Drafts written on the GitLab website are not shown. New comments of others, and answers of agents on GitLab, show up when you open the review again (`:Review 90`).
- `gd` works on unchanged and added lines, not on removed ones. While older commits are shown, it does not work on lines that newer ones changed.
- In one column a comment belongs to the old file if its last line is a removed one, else to the new file. A selection may start in removed lines and end in added ones.
- With spaces ignored (`\w`), added or removed empty lines still show, and `+` and `-` count what is shown. Comments are still sent for the real change.
- Generated files are recognized by their name (`*.lock`, `*-lock.json`, `go.sum`) or by "@generated", "DO NOT EDIT" or "automatically generated by" in their first 10 lines. GitLab's own list of them is not asked for.

Needs Neovim 0.13, `git`, `glab` (logged in), and [worktrunk](https://worktrunk.dev) (`wt`) for `gd` when no matching worktree exists. Agents need `claude`, and `rex` to reach a running session. Colors need the treesitter parser of the language.

## Colors

Mixed from the active colorscheme. To change one, set its group, for example `ReviewAdd`, `ReviewDelete`, `ReviewAddWord`, `ReviewDeleteWord`, `ReviewHeader` (path above a file), `ReviewHeaderLine`, `ReviewUnfolded`, `ReviewComment` (background of a comment in the `"box"` style), `ReviewCommentBorder`, `ReviewCommentAuthor`, `ReviewBadge` (a review is on) (all in `lua/review/colors.lua`). Do it on `ColorScheme`, because loading a colorscheme clears them:

```lua
vim.api.nvim_create_autocmd("ColorScheme", {
  callback = function()
    vim.api.nvim_set_hl(0, "ReviewComment", { bg = "#22252c" })
  end,
})
```

## Tests

```sh
nvim --clean --headless -l tests/run.lua
```
