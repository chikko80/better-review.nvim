# better-review.nvim

<div align="center">

### By ~~software engineers~~ agent managers, for ~~software engineers~~ agent managers.

*The agents write the code. You still have to supervise them. Make your life easier.*

</div>

**Code review in Neovim, for GitLab and GitHub. Read big changes without getting lost.** Go to definition works right in the diff, in one long scroll or one file at a time. Hide what is boring, mark what you have read, comment, approve and merge, without a browser.

**You do the review. Claude helps on the way: ask when something is unclear, and let your agent fix what you found.**

**Works in any terminal, best in [Rex](https://www.superlogical.com/rex).**

> **Actively developed.** I use it every day for my own reviews and keep improving it along the way, so expect new things often, and a small change here and there.

![In Rex: a merge request is opened from the list of all projects, tests and docs are hidden, the files are put into chapters, the code map and one column are shown, Claude answers a question, go to definition leads to a bug, which gets a comment, changes, files and chapters are marked as reviewed, the agent that wrote the code fixes the comment, only the new change is reviewed, and it is approved and merged](https://github.com/chikko80/better-review.nvim/releases/download/v1.3.0/workflow.gif)

- **[Made for reading code](#made-for-reading-code)**: go to definition works right in the diff, in one long scroll, side by side or in one column
- **[Less to read](#read-less-understand-more)**: one key hides tests, docs, imports and comments, another one marks the same change in many files
- **[From the list to the merge](#from-the-list-to-the-merge)**: see what is ready in all your projects, comment, approve and merge, without a browser
- **[Chapterize](#chapterize)**: 40 changed files become a few chapters with a summary, and hints where a bug may be
- **[Ask while you read](#ask-while-you-read)**: Claude knows the whole merge request and answers in a chat next to the code
- **[Works with your agents](#work-with-your-agents)**: `S` hands your comments, or an answer from the chat, to the Claude Code session that wrote the code. It fixes and pushes

Chapters, questions about the code and agents need [Claude Code](https://claude.com/claude-code). What opens or finds tabs needs Rex. Everything else works without them. Pull requests that add other agents or terminals are welcome.

> **GitHub support is new and untested in daily use.** It was only tried on a small test project so far. If something is wrong, please open an issue.

The same keys and menus work on GitLab and GitHub: which one it is comes from the remote of your checkout. "Merge request" on this page means pull request too. The recordings show GitLab. Their projects, people, Claude Code sessions and Claude's answers are made up, waiting is cut short, and the yellow captions are only there.

**[Install](#install)** · [Try it without installing](#try-it-without-installing) · [Keys](#keys) · [Settings](#settings) · [What comes later](FEATURES.md)

## Chapterize

A list of files from A to Z is the worst order to understand a change. Press `\p`, and Claude reads the merge request first. That takes a few minutes, and you can go on meanwhile. Then you have:

- **Chapters in reading order**: first what a thing is, then what uses it. What needs little attention, like tests and docs, comes last. Each chapter says in a sentence or two what it does.
- **A summary** of the whole merge request on top.
- **Suspicious spots**: up to 5 places that deserve a closer look. `Enter` goes there.
- `r` on a chapter marks all its files as reviewed. Chapters where a quick look is enough say `skim`.

Claude only sorts and hints. It never marks anything as reviewed, never posts anything, and every file is always there, also one that it forgot. You can chapterize several merge requests from the overview, and they are ready when you come to them. [More about chapters](#chapters)

## Read less, understand more

![19 changed files: only real code, one column, the code map, the same change in five files marked at once, the next warning, and the menu of all keys](https://github.com/user-attachments/assets/6cb4b450-ca63-422f-ae76-77166ee0c283)

- **[Only real code](#less-to-read)** (`\x`): hides tests, docs, imports and comments, and shows them again.
- **[The same change in many files](#less-to-read)** (`M`): read it once, and mark all of them.
- **[Code map](#code-map)** (`\m`, only Rust): what changed by name, and what calls what.
- **[Warnings](#warnings)** (`]w`): a test was removed, a check is gone, there is a new `unwrap()`. In Rust and Python.
- **Mark as you go**: one change (`m`), a file, a folder or a chapter (`r`). It folds up, and `]u` goes to the next file that is left.
- **[Only what is new](#since-your-last-review)**: when new commits come, you see those, and not everything again.

## Made for reading code

- **[LSP support](#lsp-support)**: `gd` goes to the definition, or shows what uses it, with the language servers you already have. Also outside of the merge request, and in libraries.
- **One long scroll** with all files, like in [tuicr](https://github.com/agavra/tuicr): side by side, or in one column (`\s`). Too much? `\o` shows one file at a time.
- **It is a normal buffer**: moving, `/`, visual mode, yank and splits work as always.
- Syntax colors from treesitter, and changed words stand out.
- `Enter` unfolds hidden lines or the whole file, in grey, so you still see what has changed.
- A file list with folders, and a box to pick commits, or step through them one by one (`]g`).
- The description in a floating window (`D`), and a menu of all keys (`g?`).
- It goes back to the line where you stopped, also after `:restart`.

## Ask while you read

![A question about selected lines, a second one that waits in line, both answers come in next to the code, Enter goes to the line that an answer names, a question about the whole merge request, and its answer is given to an agent](https://github.com/chikko80/better-review.nvim/releases/download/v1.3.0/chat.gif)

Something is unclear? Press `a` and ask. Claude knows the whole merge request.

- **You read on**: the answer comes in a chat next to the code. You see what Claude does, like which file it reads, and can ask the next question already.
- **Point at it**: select lines or a comment (`V`, then `a`), or press `a` on the name of a file.
- **`Enter` on an answer** goes to the code it talks about.
- **A bug?** `S` gives the answer to a running Claude Code session, which fixes the code and pushes.
- **Vim's keys** work where you type, and the chat is still there tomorrow.

Only you see the chat, and the Claude in it can only read files. [More about the chat](#chat-with-claude)

## Work with your agents

- **[Hand over an answer](#chat-with-claude)** (`S` in the chat): Claude has explained what is wrong, and the agent that wrote the code fixes it. You don't have to write a comment first.
- **[Hand over your comments](#agents)** (`S`): pick a running Claude Code session. The one that made the merge request is on top. It fixes the code, pushes, and answers below your comments. Resolving them is up to you.
- **Go to the session** that made the merge request (`gs`).

You don't need a merge request for that. `:Review local` shows [what your agent has just changed](#local-changes), and `:Review file` takes comments on [any file as it is](#whole-files). Nothing is posted:

![Local changes get a comment, a Claude Code session fixes the code, and back in the review are its answer and only what is new](https://github.com/user-attachments/assets/af8cb314-809b-4fd4-af0b-44cbdc1bd396)

## From the list to the merge

![The open merge requests below the Claude Code session that made them: filtered, three are chapterized at once, the merged ones, and an agent is told to rebase one with conflicts](https://github.com/user-attachments/assets/fefc3e9e-36d3-4b37-9c8c-93a9f2d5eba8)

`:Review` lists the open merge requests: what is ready, what you have reviewed, and which session made it. `:Review all` does that for [all your projects](#all-projects), in Rex also as a popup. [Stacks](#stacks) stay together. `S` opens a menu: approve, merge, chapterize, tell an agent to rebase.

![In a review: an answer to a comment, two new comments that wait until they are sent together, and the approval](https://github.com/user-attachments/assets/f63e0ba3-bdfa-4ab8-b50a-3a052f1d4362)

Comment on one line (`c`) or several (`V`, then `c`), and answer others (`c` on their comment). Each one is posted right away, or you start a review (`R`) and send them together (`S`). The same menu approves and [merges](#can-it-be-merged), or says what is still in the way.

## Install

You need:

- Neovim 0.13 or newer (0.12 crashes)
- `git`
- for GitLab: [`glab`](https://gitlab.com/gitlab-org/cli), logged in with `glab auth login`
- for GitHub: [`gh`](https://cli.github.com), logged in with `gh auth login`
- the treesitter parser of your languages, for colors

Optional:

- [worktrunk](https://worktrunk.dev) (`wt`): makes the folder for go to definition, if you have no worktree of the merge request
- [Claude Code](https://claude.com/claude-code): answers your questions in a [chat](#chat-with-claude), [chapterizes](#chapters) the files, and the overview says which session made a merge request
- the Rex terminal, together with Claude Code: gives your comments to a [running agent](#agents), and `gs` goes to its tab; and [`:Review all`](#all-projects) knows which projects are open

`:checkhealth better-review` says what is missing.

With lazy.nvim:

```lua
return {
  "chikko80/better-review.nvim",
  cmd = "Review",
  event = "SessionLoadPost", -- to come back after :restart
  opts = {}, -- see Settings
  keys = { { "<leader>gr", "<cmd>Review<cr>", desc = "Review merge request" } },
}
```

## Try it without installing

Clone this repo, go to a checkout of your project, start nvim with your own config plus the clone, and open a merge request:

```sh
git clone https://github.com/chikko80/better-review.nvim ~/better-review.nvim
nvim -c 'set rtp+=~/better-review.nvim | runtime plugin/better-review.lua'
```

```vim
:Review
:Review 90
:Review https://gitlab.com/group/project/-/merge_requests/90
:Review https://github.com/owner/project/pull/90
:Review all
:Review local
:Review file
```

`:Review` alone opens the [overview](#overview), `:Review all` that of [all projects](#all-projects).

A link also works from another project, if the linked one is checked out next to it.

(`--cmd 'set rtp^=...'` does not work with LazyVim: it resets the runtime path.)

## Overview

`:Review` shows the open merge requests of the project (the 100 last changed) in a buffer: what is ready to merge, and what you have reviewed. `Enter` opens one, and closing it with `q` comes back. It looks for news each time you come to it. The first line says what you look at: `↻ old list from 14:02, loading the new one…`, then `✓ up to date, 14:05`, or `✗ not up to date`. A session of nvim (`:mksession`, `:restart`, persistence.nvim) brings it back if `'sessionoptions'` contains `globals`.

They are grouped by the [Claude Code](https://claude.com/claude-code) session that made them, with what it is doing: `working`, `idle`, or `closed` if it is not running. If several worked on one, the last one counts. The review says it too, above the file list, and `S` offers that session first. `gs` goes to its tab in Rex.

That comes from the logs Claude Code writes on this computer, in `~/.claude` and all `~/.claude-*`. They are only read. So there is no session for merge requests that others made, or whose log is gone. The format of the logs is not documented: if it changes, the names are missing, and the rest still works.

To start with it where there is no session of nvim yet, call `vim.cmd("Review")` in your config.

### Stacks

Merge requests that build on each other (one goes into the branch of another) are kept together, the first one to review on top:

```
   ┌ Fast checkout · 3 merge requests · 1 reviewed · go on with !23
   │ !20  ✓ reviewed   ✓ ready      Types  (Ann)
   │ !23  ○ to review  ◆ 1 thread   Cart  (Ann)
   └ !25  ○ to review               Payment  (Ann)
     !24  ○ to review  ✓ ready      Something else  (Bo)
```

The name is what all titles have in `[ ]` (it is left out in the titles), or else the branch of the first one. If several build on the same one, they are indented below it. If one is blocked by the one before it, only the review says so. All stacks are below the others. In a review, the lines above the file list say `stack: 2 of 3, on top of !20`, and `]s` and `[s` go to the next and the previous one.

### All projects

`:Review all` shows the merge requests of several projects, each below its project, with the Claude Code session at the end of the line. The keys are the same, and `/` also finds the name of a project. The list of the last time is there at once, and changes when the new one has come.

Which projects, and in this order:

- in the [Rex](https://www.superlogical.com/rex) terminal those that are open in one of its tabs, whatever runs there, in the order of the tabs
- then the folders in `projects`, in your order

```lua
projects = { "~/code/shop", "~/code/blog" }, -- in the settings
```

`Enter` opens a merge request in this nvim. In Rex it goes to the tab where nvim runs in that project, and opens it there. If there is none, it opens a new tab, in the Rex session `rex_session`.

`Shift-Enter` does the same in the background: the overview (also the popup) stays, and the review waits in the other tab.

`:Review! all` is for a popup: `q` and `Esc` close nvim, and so does opening a merge request in another tab. As a popup in Rex, in its `init.lua`:

```lua
rex.bind("shift+cmd+m", function()
  rex.session.new_layer({
    bounds = { 0.08, 0.08, 0.84, 0.84 }, -- x, y, width, height: a share of the window
    focus = true,
    layout = rex.layout.block({
      flavor = "com.superlogical.terminal.shell",
      -- The PATH has to have nvim, glab or gh, claude and rex
      options = { shell = "none", cwd = os.getenv("HOME"), command = { "/bin/sh", "-c",
        [[PATH="$HOME/.local/bin:/opt/homebrew/bin:$REX_BIN_DIR:$PATH" exec nvim -c "Review! all"]] } },
    }),
  })
  return true
end)
```

A new tab runs `nvim '+Review 90'`. That also works if your config loads a session of nvim at the start: the review comes on top of it.

## Local changes

`C` comments on everything, `c` on the name of a file comments on that file, `A` lists the comments.

`:Review local` shows what the checkout you are in has that the default branch has not: your commits, what is not committed, and new files (ignored ones not). It needs no GitLab or GitHub, and no remote.

- It compares with the commit where your branch left the default branch: `origin/HEAD`, or else `origin/main`, `origin/master`, `main` or `master`. The file list says which. On the default branch itself you see what is not pushed.
- Files count as they are on disk: save them first. Coming back to the terminal tab with the review (if it tells nvim about that), or `:Review local` again, looks for changes. Your line stays where it is, and nothing happens while you write a comment.
- After `S` gave your comments to an agent, only what changed since is shown (`new since you told an agent`), committed or not, also in a later nvim. Your comments on lines that were changed are on the left, where those lines are. `gc`, then `a` shows everything again. It counts from what was on screen when you told the agent the last time. If that is gone, for example after a rebase, you see everything.
- In the box with the commits, the first line is what is not committed.
- `r` marks belong to the content, so a file stays reviewed when you commit it, and not when it changes: then only what is new in it is open. The same for `m`.
- `c` writes comments that stay on this computer, one list per folder and branch. `S` gives them to an agent or deletes them all, `x` resolves one, see [Agents](#agents). Sending, approving and the description need a merge request, and say so.
- `gd` works right in your checkout.
- The repository is only read: no file, branch, or staged change is touched. What is not committed goes into a temporary folder that is gone when you close nvim. Only when you tell an agent, it is kept in `~/.local/state/nvim/better-review.nvim/states`, readable by you alone: the last 10 times, and nothing over 20 MB.

## Whole files

`:Review file` opens the file you are in as a review: all of it, in one column, at the line of the cursor. There is no change in it, so nothing is red or green. It is for code that you talk about with others or want to have changed: write comments on it, then give them to an agent.

- `\a` adds more files and goes there: with the picker of [snacks.nvim](https://github.com/folke/snacks.nvim) several at once (`Tab`), else one. `:Review file` in another file adds that one. `\d` takes the file under the cursor out, and asks first if it has comments.
- There is one list of files per checkout. It stays, with its comments, until you take the files out, or start over with `S`. `:Review file` where no file is open shows it again.
- `S` gives the comments to an [agent](#agents). It is told that they are about the code as it is and not about a change. Its answers come up below them.
- `a` asks [Claude](#chat-with-claude), `gd` goes to a definition, `r` folds a file you are done with. The keys that are about changes, commits or a merge request only say that there are none.
- Files count as they are on disk: save them first. If one changes there, it is shown again when you come back to the terminal tab, or with `:Review file`. The comments stay on their lines.
- The files have to be in a git checkout.

## LSP support

`gd` on a name goes to its definition, `Ctrl-o` comes back:

- **The file is in the merge request**: you jump to that line in the review.
- **The file is not in the merge request**: it opens in a floating window over the review, also if it is from a library. `gd` and `Ctrl-o` work in there too. `Enter` opens it as a normal file, with everything else your language server can do, like hover and references.

`gd` on the definition itself shows what uses it, like in VS Code: a list with the files of the review on top (`●`). Picking one goes there the same way, and `Ctrl-o` comes back. If there is only one use, you go there directly. Imports are left out, if nvim has a tree-sitter parser for the language.

There is nothing to set up here: it asks the language servers of your own config. They see the whole project and not only the diff, because they run on a real checkout of the merge request.

## Agents

`S` hands your open comments to a [Claude Code](https://claude.com/claude-code) session that is already running in a tab of the Rex terminal. This part needs Rex; without it, `S` does not offer it. Pull requests for other terminals or tmux are welcome: all that talks to Rex is in `lua/better-review/agents.lua`. In a merge request there are three ways:

- **Keep them here, tell an agent**: nothing is posted. The agent answers below your comments, only you see that.
- **Post them to GitLab** (or GitHub)**, tell an agent**: the agent is told about those that were posted, and answers there. It posts with your login, so its answers start with `CLAUDE: `.
- **Post them to GitLab** (or GitHub): no agent.

If comments of yours are posted and open already, `S` can also tell an agent about those. For local changes there is only the first way.

Then you pick the session. The one that made the merge request comes first, with `★ made this`; if it is closed, the title of the list says so. Those in the folder of the review come next, then those in other folders of the repository. It gets one line that names a file with the instructions: fix or answer every comment, push the fixes if it is a merge request, never resolve anything. That is up to you, with `x`.

The last line of the list, `+ New Claude session in a new tab`, starts one: in the folder of the review, with your comments as its first message. It is a tab of the Rex session you are in, and Rex shows it, because Claude Code may first ask whether it can trust the folder. It is also there if no session is running.

- A session that works gets the message too, and reads it when it can. One that asks you something does not: the text could answer its question. If something is typed in its prompt already, the line is put behind it and not sent, and you are told.
- If it does not work, your comments are still there.
- Comments that are only here work like posted ones: `c` answers, `x` resolves and opens again. Only open ones are given to an agent the next time. Its answers show up by themselves. If you post a comment later, what you added below it goes along, the answers of agents do not.
- The agent answers a local comment with `nvim --clean --headless -l answer.lua …` from this plugin. Allow that command in Claude Code if it asks each time.

### Comments from an agent

An agent can also write the first comment. The one that made a merge request knows best where things are: "add local comments where each of the 10 bugs is fixed". Then `]t` goes from one to the next.

The skill [`better-review-comments`](skills/better-review-comments/SKILL.md) tells it how. Link it, or copy the folder (this path is that of lazy.nvim):

```sh
ln -s ~/.local/share/nvim/lazy/better-review.nvim/skills/better-review-comments ~/.claude/skills/
```

Then ask for it in your own words, or with `/better-review-comments`. It needs no Rex, and other agents that know skills can use it too.

- **Local** is the default: only you see them, below the lines, as `Claude`. `c` answers, `x` resolves, `dd` deletes. They are never posted, also not when you post yours. `S` gives those that you answered to an agent.
- **Posted**, if you say so: they go to GitLab or GitHub with your login, so they start with `CLAUDE: `.
- Each comes with the code of its line. If that is not what the line says, none is written, so they do not land in the wrong place.
- Only for a merge request or pull request, on lines that its diff shows.

## Chat with Claude

Ask while you read, and go on reading: the answers come in a chat on the right of the code.

- `a` asks. Claude knows the whole merge request, or all local changes: with the first question it gets the title, the description and the changes of all files. So the first answer to a big one takes longer, and the next ones are quicker.
- `a` on the name of a file, also in the file list, asks about that file. To ask about lines or a comment, select them first: `V`, then `a`. Anywhere else only your question is sent.
- You type in the box below the chat, with all of Vim's keys. `Enter` sends the question, and the cursor is back in the code; `Shift-Enter` makes a new line. `Esc` in normal mode or `q` goes back without sending: the text stays, and `a` goes on with it. If you select other lines first, it is about those.
- While Claude works you see what it does, like which file it reads, and the answer as it is written.
- You can ask more at once: they wait in line. The chat opens by itself, `\i` closes and opens it. It takes the place of the [code map](#code-map).
- `Enter` in the chat goes to the place in the code that the line names, like `src/cart.lua:12`, or to what the question was about.
- The chat can only read. To have the code fixed, press `S` on an answer: "Tell an agent to fix it". From the code it is the last answer, while the chat is open. You can add a sentence, or just press `Enter`. Then you pick the session, like for [comments](#agents): the one that made the merge request comes first. It gets your question, the answer and up to three questions before that. It checks whether the answer is right, fixes the code and pushes. Nothing is posted: what it did, it says in its own tab (`gs`). This needs Rex.
- There is one chat per review, and Claude remembers what was said in it. It goes on while the chat or the review is closed, and you are told when an answer is there. It is still there tomorrow. `S` starts a new one.
- If the files are in [chapters](#chapters), Claude knows them too: ask "explain chapter 5".
- After new commits, or if you pick other ones, the chat says that the code has changed, and Claude hears it with your next question.
- Only you see it: nothing of it goes to GitLab or GitHub.

It is `claude -p` in the folder of the review. It can only read files in there, and uses no settings, hooks or plugins, also none of the project. Claude Code keeps the chat like its other sessions. [`claude_model` and `claude_effort`](#settings) say which model answers, and how long it thinks.

## What happens on open

- The diff comes from local git. The first time, `glab` or `gh` is asked for the commits, which takes about a second. After that they are remembered, so the diff is there at once and they are only asked whether something changed.
- Missing commits are downloaded without changing any branch.
- In the background, the folder for `gd` is prepared: a worktree that is at the merge request's commit, or else a new one from `wt switch mr:<number> --no-hooks` (`pr:<number>` on GitHub), so no commands of the project run. The file list shows how that goes. If the branch was in a worktree whose folder is gone, git forgets that worktree first (`git worktree remove`; the branch stays, and one that is locked too). If the new folder is at an old commit, because your local branch was, it is moved to the newest one. A folder that was there before is not touched by itself, somebody may be working in it: you get a warning, and `S` has "Update the folder to the newest version". Both move the branch too, also after a rebase, and only if nothing can get lost: all in the folder is committed, and every commit was pushed at some time. Else the warning says what is in the way.
- The language server starts at the first `gd`, not on open.

## Keys

They only exist inside the review. Everything else is normal vim: moving, `/`, visual mode, yank. `/` finds what is shown, not hidden lines or closed files. All of them [can be changed](#change-the-keys).

The defaults are the ones known from vim, diffview.nvim, octo.nvim and other review plugins, where there is one. Those that switch how the review looks start with `<localleader>`, which is `\` if you have not set it. The code cannot be edited here, so keys like `c`, `r` or `x` are free.

| Key | Name | |
|---|---|---|
| `]f` `[f` | `next_file` `prev_file` | next, previous file |
| `]u` `[u` | `next_unreviewed` `prev_unreviewed` | next, previous file that is not reviewed |
| `[U` | `first_unreviewed` | first file that is not reviewed, from anywhere |
| `]c` `[c` | `next_change` `prev_change` | next, previous change; not those that are reviewed |
| `]t` `[t` | `next_comment` `prev_comment` | next, previous comment, also in a closed file or change: that one opens. A bracket next to the line numbers shows which lines a comment on several lines is about |
| `]g` `[g` | `next_commit` `prev_commit` | only the next (newer), previous commit; after the last one all are shown again |
| `]s` `[s` | `next_in_stack` `prev_in_stack` | next, previous merge request of the [stack](#stacks), in place of this one |
| `]w` `[w` | `next_warning` `prev_warning` | next, previous place of a [warning](#warnings), also in a closed file, test or change: that one opens. After the last one it goes on with the first |
| `Enter` | `open` | whole file, or only its changes; on the name of a reviewed or generated file: open or close it; on a "lines hidden" row: show that part; on a reviewed change: show it; on a comment: open or close it; in the file list: go to the file, open or close the folder (a mouse click does the same); on a [warning](#warnings) there: go to the first place of it |
| `za` | `fold` | close the file to one line, or open it; also in the file list |
| `r` | `reviewed` | the file is reviewed: folds it, but not if it has an open thread, and goes to the next one that is not; again: not reviewed. On a folder in the file list: all files in it, also in its subfolders; if all of them are reviewed, it takes the marks away. The marks are only on this computer, GitLab and GitHub do not know them |
| `m` | `reviewed_change` | the change under the cursor is reviewed (all of it: as far as the bar next to the line numbers goes without a hole): folds it to one line, and goes to the next one that is not; again: not reviewed. `Enter` on that line only shows it. Where no change is, `m` goes to the next one that is not reviewed. With the last change the whole file is reviewed, and until then the file list says how far you are, like `3/7`. A change with an open comment is not folded. When new commits change a reviewed file, only what is new in it is open. In the [code map](#code-map): the function under the cursor. This takes the place of vim's `m` for bookmarks |
| `M` | `reviewed_same` | the same for this change and all that say the same, in all files, see [Less to read](#less-to-read). On the name of a file, also in the file list: all files of its type, like all `.md` files; if all of them are reviewed, it takes the marks away |
| `u` | `undo_mark` | takes back the last marks, no matter if `r`, `m` or `M` set them or took them away, and goes back to where that was; again: those before. It forgets them when you close the review, pick other commits or new ones come. |
| `c` | `comment` | write a comment on this line or the selected ones; on a comment of yours: change it (if it is posted, it is changed there right away); on another one, also of an agent: answer it. `Enter` posts it, or in a review keeps it here, `Shift-Enter` makes a new line, `Esc` closes the window and drops the text. On the name of a file, also in the file list: write one on the whole file |
| `C` | `comment_all` | comment on the whole merge request, or on all local changes. It is shown above the first file |
| `a` | `ask` | [ask Claude](#chat-with-claude). It knows the whole merge request. On the name of a file, also in the file list: about that file. With lines or a comment selected (`V`): about those. So `ap` and the like do not work in visual mode, unless you change this key |
| `dd` | `delete_comment` | delete your comment, also if it is posted, or one that an agent [started here](#comments-from-an-agent); asks first, `Enter` is yes |
| `x` | `resolve` | the comment is resolved, for everyone if it is posted: folds it to one line; again: open. Resolved ones are folded when you open a review |
| `A` | `list_comments` | list of all comments, open ones first. Type to filter, for example `open`, a name or a file; `Enter` goes to the comment and opens what is closed. If it is not in the commits you picked, all are shown again |
| `R` | `start_review` | start a review: your comments wait on this computer, a yellow badge says how many, and the frame is yellow. What could not be posted stays, to try again. Again: end it. It stays on when you close nvim |
| `S` | `send` | menu: post your comments, give them to an agent (in Rex), or both; all that the menu of the [overview](#can-it-be-merged) can do: approve, merge, close, draft or ready, rebase, [chapterize](#chapters), also again, go to the Claude Code session; reset the review, which takes away all your marks (`u` brings them back) but no comments; delete your comments that are only here |
| `gd` | `definition` | go to definition, on unchanged and added lines. If the merge request does not change that file, it is shown in a floating window: `gd` and `Ctrl-o` work in there too, `Enter` opens it as a normal file, `q` or `Esc` closes it |
| `Ctrl-o` | `back` | back, also from a definition |
| `D` | `description` | the whole description in a floating window, as one text to search and copy; `D`, `q` or `Esc` closes it |
| `gc` | `commits` | go to the box with the commits (`Tab` gets there too) |
| `\c` | `toggle_commits` | show or hide that box; remembered |
| `\s` | `toggle_one_column` | side by side, or one column: removed lines above the added ones, with the old and the new line number; remembered |
| `\o` | `toggle_one_file` | only this file, or all files in one long scroll; remembered. `]f` `[f` and the file list show another file, and the jumps to changes and comments go on in the next one. Comments on the whole merge request are above the first file |
| `\r` | `toggle_reviewed_files` | hide reviewed files, or show them again; remembered. The file list says how many are hidden. One with an open thread stays, and one that `gd` or `Ctrl-o` leads to comes back until you mark it again |
| `\w` | `toggle_spaces` | ignore changes of spaces and tabs, like `git diff -w`, or show them; remembered |
| `\a` `\d` | `add_file` `remove_file` | add files, take this one out; only for [whole files](#whole-files) |
| `\m` | `toggle_map` | the [code map](#code-map) on the right of the code, or close it; remembered |
| `\i` | `toggle_chat` | the [chat with Claude](#chat-with-claude) on the right of the code, or close it |
| `\p` | `toggle_chapters` | [chapterize](#chapters): Claude puts the files into chapters, in the order to read them; again: folders |
| `\g` | `toggle_grey` | unfolded code: grey, or normal syntax colors; remembered |
| `\x` | `toggle_real_code` | only real code: hide tests, docs, imports and comments, or show them again, see [Less to read](#less-to-read); remembered |
| `\/` | `toggle_comments` | hide changes of code comments, or show them, see [Less to read](#less-to-read); remembered |
| `\t` | `toggle_tests` | close tests to one line, or show them, see [Less to read](#less-to-read); remembered |
| `\f` | `toggle_moved_files` | files that were only moved count as reviewed, or not, see [Less to read](#less-to-read); remembered |
| `Tab` | `switch_window` | file list, old half, new half (in one column: file list, code). `Ctrl-i` is the same key in many terminals, so it does not jump forward in here |
| `q` | `close` | close |
| `g?` | `help` | menu of all your keys, in groups; the next one you press runs. `g?` in there: the help, which says more about each |

In the box with the commits (there is one if the merge request has at least two; `✓` are the ones shown):

| Key | Name | |
|---|---|---|
| `Space` | `commit_toggle` | add or remove a commit. They are always in a row: what is in between comes along, and removing one in the middle removes the older ones too. If all are shown, it takes only this one. With several selected (`V`): only those |
| `Enter` | `commit_only` | only this commit |
| `a` | `commit_all` | all commits |
| `Esc` or `Ctrl-o` | `commit_leave` | back to the code |

In the [overview](#overview) (more about it [below](#can-it-be-merged)):

| Key | Name | |
|---|---|---|
| `Enter` | `list_open` | open the merge request |
| `Shift-Enter` | `list_open_behind` | open it in the background and stay in the overview |
| `o` | `list_browser` | open it in the browser |
| `gp` | `list_pipelines` | open the page with all pipelines of the project in the browser, on GitHub its Actions |
| `S` | `list_menu` | menu: open, approve, merge, close, draft or ready, tell an agent to rebase it (if it has conflicts), [chapterize](#chapters), go to the Claude Code session. With several lines selected (`V`): chapterize all of them |
| `/` | `list_filter` | show only what matches |
| `p` | `list_paste` | go to the merge request whose link or number you copied; pasting with the terminal (`Cmd-v`) does the same |
| `Esc` | `list_show_all` | show all again |
| `gs` | `session` | go to the Claude Code session that made it; also in a review |
| `Ctrl-d` | `list_hide_drafts` | hide the drafts, or show them again |
| `Ctrl-t` | `list_closed` | the merged and closed merge requests, the last changed first, and back to the open ones. On GitLab they are what is not open of the 100 last changed in each project, on GitHub the last 100. The list is kept for 5 minutes, or until one of the open ones is merged or closed |
| `Ctrl-Shift-d` | `list_draft` | ready, or a draft again |
| `Ctrl-Shift-m` | `list_merge` | merge; on GitLab also: when the pipeline passes, or cancel that |
| `q` | `close` | back to the file before |

### Change the keys

With the names from above, in the [setting](#settings) `keys`: one key, several, or `false` for none. What you leave out keeps its default.

```lua
keys = {
  next_file = "}",
  prev_file = "{",
  next_change = { ")", "]c" },
  toggle_one_column = "<leader>us",
  ask = false,
},
```

With [which-key.nvim](https://github.com/folke/which-key.nvim), keys that start the same are a menu too: press `]`, `[`, `g` or `\\` and wait a moment. In a review these menus show only its own keys. Vim's keys, like `gg`, still work.

If your key is the default of something else, yours wins, and the other one needs a new key. The help and the hints show your keys. Fixed are only `Esc` in floating windows, `Enter` in the one of `gd`, and `Enter` and `Shift-Enter` where you write a comment.

## Settings

With lazy.nvim in `opts`, else with `require("better-review").setup({ … })`:

```lua
opts = {
  one_column = true,
  keys = { next_file = "}", prev_file = "{" },
},
```

You do not have to call `setup`. Each setting is also a variable, for example `vim.g.review_one_column`: that way you can change it later, and most show with the next review you open.

| Setting | Default | |
|---|---|---|
| `keys` | not set | Your own keys, see [Change the keys](#change-the-keys). |
| `grey_unfolded` | `true` | Lines unfolded with `Enter` are grey. `false`: normal syntax colors. `\g` switches it, and from then on its last choice counts. |
| `one_file` | `false` | `true`: reviews show one file at a time. `\o` switches it, and from then on its last choice counts. |
| `hide_reviewed` | `false` | `true`: reviewed files are not shown. `\r` switches it, and from then on its last choice counts. |
| `hide_drafts` | `false` | In the overview: `true` hides drafts. `Ctrl-d` switches it, and from then on its last choice counts. |
| `hide_commits` | `false` | `true`: the box with the commits is not shown. `\c` switches it, and from then on its last choice counts. |
| `map` | `false` | `true`: the [code map](#code-map) is open on the right. `\m` switches it, and from then on its last choice counts. |
| `one_column` | `false` | `true`: reviews open in one column. `\s` switches it, and from then on its last choice counts. |
| `ignore_space` | `true` | `false`: lines that differ only in spaces and tabs are shown as changed. `\w` switches it, and from then on its last choice counts. |
| `real_code` | `false` | `true`: tests, docs, imports and comments are hidden, see [Less to read](#less-to-read). `\x` switches it, and from then on its last choice counts. |
| `hide_comments` | `false` | `true`: changes of code comments are not shown, see [Less to read](#less-to-read). `\/` switches it, and from then on its last choice counts. |
| `fold_tests` | `false` | `true`: tests are closed to one line, see [Less to read](#less-to-read). `\t` switches it, and from then on its last choice counts. |
| `skip_moved_files` | `false` | `true`: files that were only moved or renamed count as reviewed, see [Less to read](#less-to-read). `\f` switches it, and from then on its last choice counts. |
| `claude_config` | not set | The config folder of Claude Code (`CLAUDE_CONFIG_DIR`) for questions with `a` and for [chapters](#chapters), for example `"~/.claude-work"`. It decides which login is used. Not set: the one nvim was started with. A new session from the list of `S` uses it too. Sessions are found in `~/.claude` and all `~/.claude-*`. |
| `claude_command` | `claude` | What starts a new session from the list of `S`, typed into your shell, so an alias works too. Then `claude_config` does not count for it. |
| `claude_model` | not set | The model that answers questions with `a` and [chapterizes](#chapters), for example `"opus"`, `"sonnet"` or a full name. Not set: the default of Claude Code. |
| `claude_effort` | not set | How long it thinks about them: `"low"`, `"medium"`, `"high"`, `"xhigh"` or `"max"`. Not set: the default of Claude Code. |
| `chapters_tree` | `false` | `true`: the files in a [chapter](#chapters) are shown as a tree of folders. In a chapter, the files of a folder then come after each other, also in the code. |
| `projects` | not set | Folders of the projects that `:Review all` always shows, see [All projects](#all-projects). |
| `rex_session` | not set | Name of the Rex session where `:Review all` opens a new tab. Not set: the one you are in. |

Colors can be set too, see [Colors](#colors).

The review behaves like a file: it opens in the current window, `:buffer` or `Ctrl-o` leave it and come back to the same place, and a split puts a file next to it. The file list and the old half follow the window with the new half.

With [our fork of winbuf.nvim](https://github.com/chikko80/winbuf.nvim) it is also in the row of files of its split, and its keys to switch, move and close files work on the review.

`:restart` brings a review back if `'sessionoptions'` contains `globals` (LazyVim sets that).

A jump scrolls to a target less than one screen away, if your nvim animates scrolling (LazyVim does), and lands at once on anything further.

Moving in the file list (`j`, `k`, a search) shows the file under the cursor in the code. The cursor stays in the list, `Enter` goes to the file, and `Ctrl-o` there goes back to where you were before.

Everything that changes something on GitLab or GitHub says so while it is on its way, and then that it worked or why not; with snacks.nvim's notifier in one box that changes: blue, then green or red.

Coming back to the terminal tab with the review (if it tells nvim about that) looks for new commits and comments. Your line and the commits you picked stay, and nothing happens while you write a comment.

Opening a review again goes back to the line where you closed it, but what you opened or closed by hand is as at first. If that line is gone, it goes to the closest one.

### Chapters

For a merge request with many files: `\p` chapterizes it, so Claude reads it first. That takes a few minutes, and you can go on meanwhile. Then the files are in chapters, in the order to read them, in the list and in the code. Above the first file of a chapter is what it does. `r` on a chapter in the list marks all its files as reviewed, `Enter` closes or opens it. With `chapters_tree = true` the files in a chapter are in their folders. Chapters where a quick look is enough say `skim`, and are closed in the list at first; their code is there as always.

It also names up to 5 suspicious spots. Each has a line at the top of the list, and `Enter` goes there. In the code a few words are behind the line, like with the other warnings, and `Enter` says more. They can be wrong, and only you see them.

Claude only sorts and hints: nothing is marked as reviewed by itself, and a file that it forgot is in `Not sorted`. So are files that are new after more commits. The chapters are saved with the review. If the code has changed since, the list says so. Then, or with another model or effort, `\p` asks whether to chapterize it again. It can only read the code, and all changes are sent to it, as with a question about the whole merge request.

The [overview](#overview) can chapterize too: `S` on a merge request, or on several that are selected with `V`. Claude reads 3 at a time in the background, also after nvim is closed. The overview says how it goes: `↻ chapters` while it reads, then `✓ chapters`, `● old chapters` if there are new commits since, and `✗ chapters` if it failed; `S` says why.

### Code map

An experiment, and only for Rust: if no Rust file has changed, `\m` says why there is none. `\m` opens a window on the right, next to the code, and closes it again. It shows what has changed by name: first structs, enums, traits and constants, then the functions as a tree. It starts at `main`, and what a function calls is below it, in the order of the calls. Of the functions that did not change, only those on the way to a change are there, in grey: `a › b` means that `a` calls `b`, and `…` that there was no room for all of them: `Enter` gives each its own line, and `za` does that everywhere, or puts all back into one line. `+` is new, `~` changed, `-` deleted, `✓` reviewed. `(+2 callers)`: two more functions call it, besides the one above it (tests do not count). `Enter` goes to the code, and the map marks where the cursor is.

`m` marks the function under the cursor as reviewed, or takes the mark away. It is only for this function, also in a new file, which is one single change in the code: that is reviewed with the last of its functions and types. The mark stays until the function changes.

Deleted functions have their own part. If a new function in another file has the same name, it says so: `now in src/shop.rs`. A function with a new name is there too, with its old one.

It needs the treesitter parser for Rust, and no language server. So it guesses which function a call means, from names and the types that are written down: a way can be wrong or missing. A function is in the map once, also if several call it. What `main` does not reach has its own part, and so have tests (closed at first, `Enter` opens them) and all other changes, by file.

### Only comments changed

With `hide_comments = true` (`\/` switches it), a file where only comments (or empty lines) changed is marked as reviewed by itself. It is closed, and its line says `✓ only comments`. `Enter` opens it, and `r` takes the mark away until the file changes again.

It works for every language whose treesitter parser is installed and knows comments. Tried with Rust, Python, TypeScript, TSX, JavaScript, Lua, C, Bash, Vim script, TOML, YAML, JSON with comments, RON, HTML and XML. Without the parser (`:TSInstall go`), and in Markdown, nothing is marked.

If in doubt, the file is not marked either:

- new, deleted and renamed files
- a comment that does something has changed, like `# noqa`, `// eslint-disable-line`, `// SAFETY:` or `#!/bin/sh`
- docstrings in Python: they are strings, not comments
- treesitter does not understand all of the file

### Less to read

The repeated changes always say so, the rest is off until you turn it on. The line of the box with the commits (without the box: the one above the code) has a word for each that is on, also for ignored spaces: ` spaces · comments · tests `.

- **Only real code** (`real_code`, `\x`): one key for all that is not real code. `\x` again brings back exactly what was there before.
  - A file is not shown if all its changes are tests, docs, imports, comments or empty lines. They do not count: with all other files reviewed, the file list says `✓ ALL 31 REVIEWED` on green, and below it `9 without real code (\x)`. One with an open thread stays and counts, and one that a jump leads to (`gd`, a comment, a warning) comes back until it is reviewed, or until you press `\x` twice.
  - In the other files, tests are one line, and so are comments and imports: `⋯ 3 import lines hidden`. `Enter` shows them. `]c` and `m` go past all of these.
  - It only hides, and marks nothing as reviewed. What is hidden in a file that is shown still counts: it says `3/5` if you have read all its code, but not its imports and tests. `r` marks the whole file. `r` on a folder or a chapter and `M` leave out the hidden files. A change that is part code and part comment or import is one change, so `m` marks all of it.
  - Docs are files like `.md`, `.rst` and `.adoc`, and names like `README` and `LICENSE`, also with `.txt`. Other `.txt` files are shown, as a program may read them.
  - Imports are found with treesitter, for example in Rust, Python, TypeScript and JavaScript. What also exports (`pub use`, `export … from`) is real code, and so is a line that is only partly an import. Settings, lock files, generated files and SQL are shown as always. If in doubt, it is shown.
- **Tests** (`fold_tests`, `\t`): test files start closed. In Rust, the changes in a `#[cfg(test)]` module are one line, also in a new file: `▶ tests · 5 changes · 120 changed lines`. `Enter` opens it. They are not reviewed by themselves: `m` on that line marks all of them, `r` the whole file. Test files are those in `test/` and `tests/`, and names like `cart_test.go`, `test_cart.py`, `cart.test.ts`, `cart_spec.rb` and `tests.rs`. Tests with an open comment stay open.
- **Comments** (`hide_comments`, `\/`): lines that are only a code comment are left out of the changes, and one line says so: `⋯ 2 comment lines hidden`. `Enter` shows them. A change of nothing but comments does not have to be reviewed, and a file with only those is marked: `✓ only comments`. It is as careful as [above](#only-comments-changed): comments that do something stay, and in a file that treesitter does not understand nothing is hidden. A line of code with a comment behind it is always shown, and so is a line with an open comment of the review.
- **The same change in many files** (`M`): behind a change that is there more than once it says `58× the same`. `M` marks it and all the others as reviewed, `M` again takes the marks away. It never happens by itself, because the same change can be right in one place and wrong in another. The same means the same removed and added lines, but for spaces. Generated files do not count.
- **Moved files** (`skip_moved_files`, `\f`): a file that has a new path, but not one changed line, is marked as reviewed by itself: `✓ only moved`. `r` takes the mark away until the file changes again. The line above every moved file also says where it was before.

### Warnings

Lines at the top of the file list say what should not be missed, but only what there is:

```
! 1 test removed
! 2 checks removed from tests
! 3 new unwrap() / panic!
```

`Enter` on such a line goes to the first place, `]w` and `[w` go through all of them, also the suspicious spots of [chapters](#chapters). A file with one has a yellow `!` in the list, and the title of the list says how many there are. The place itself has a small `! test removed` behind the line. It works in Rust and Python, if their treesitter parser is installed:

- **Test removed**: no test in the shown changes has its name now. A moved test does not count, and neither does a renamed one, as far as its name or its lines are similar.
- **Test turned off**: `#[ignore]`, or `skip` or `xfail` of pytest, on a test that was there before without it.
- **Checks removed**: a test has fewer asserts than before. If it now has a new loop or list, nothing is said, because one assert can check many things then.
- **New `unwrap()`, `expect()`, `panic!`, `todo!` or `unimplemented!`** in Rust. `lock().unwrap()` does not count.
- **New `unsafe`** in Rust.
- **New "ignore this warning"**: `#[allow(…)]`, `#[expect(…)]`, `# noqa`, `# type: ignore`, `# pylint: disable` and the like.

The last three are only for code that ships: not in tests, mocks, fixtures, examples, benchmarks, `build.rs`, and folders named `generated`. Lines that were moved or changed, but had it before, do not count. Generated files never count. No warning does not mean that all is fine: if in doubt, nothing is said.

### Since your last review

Your last review is the last time you were done: all files were marked (`r`, or `m` on all their changes), or you approved. Looking, marking only a part, or sending comments does not count. If there are commits after it, a review opens with only those, at their top, and says so; `· seen` is behind the others in the box. If the commits of your last review are gone, for example after a rebase, all are shown, and the files whose changes are the same as then keep their mark. If nothing else has changed, it stays `✓ reviewed`; the overview knows it after you have opened it once.

It counts for all commits up to the newest one shown then. With only some commits shown it counts only if you have reviewed everything before them. An approval counts for all.

### Can it be merged?

Above the file list, a bar says `✓ READY TO MERGE`, `✓ MERGED` or `✗ CLOSED`. Else `merge:` says what is in the way: draft, conflicts, the pipeline, a missing approval, open threads. Open threads are always listed, also if the project allows merging with them. It is only shown, it blocks nothing, and has nothing to do with what you reviewed. It is asked for when the review opens and when you come back to it; the open threads also change along with `x`.

The [overview](#overview) shows the same, and `✓ reviewed`, `● new commits` (since your last review) or `○ to review`. With [only real code](#less-to-read) on, `✓ reviewed` means all files with real code, else all files. If you switch it, the overview follows. `✓ approved` is there if somebody approved it, and `● 1 approval` if it needs more than that.

After a merge, GitLab forgets which of the others can be merged, and only looks again if somebody asks. The overview asks, at most every 5 minutes for a project; until GitLab is done it says `◌ checking…`. As when you open the page of a merge request, GitLab may then tell people about a conflict that it finds, and merge what is set to auto-merge.

`/` shows only the lines with what you type: `ready` is what can be merged, `to review` what you have not reviewed, `ready reviewed` both at once, `!draft` hides drafts, `!approved` those that are approved, and the name of a session shows only its merge requests. `Enter` keeps the filter, `Esc` shows all again.

`S` opens a menu for the merge request under the cursor, and the same one inside of a review: approve it, merge it, make it ready or a draft again, tell an agent to rebase it, chapterize it, go to its Claude Code session. What is not possible yet says why, and is grey with the picker of snacks.nvim. If you have not reviewed all of it, approving asks first. Two of them also have a key: `Ctrl-Shift-d` is draft or ready, `Ctrl-Shift-m` is merge. `Ctrl-d` hides all drafts, or shows them again (remembered, `hide_drafts`).

Merging only takes what is `✓ ready`, or what you can make ready. A draft with nothing else in the way: "Mark as ready and merge". On GitLab also one that waits for an approval that you may give: "Approve and merge", also if it is your own and the project allows that. After your yes it does all of it. If something else comes up on the way, it stops and says what it has done: a draft then stays marked as ready. On GitLab, if the pipeline is still running: "Merge when the pipeline passes", also together with the two others. That is GitLab's auto-merge, so you can close nvim. If the pipeline waits for a manual job, it starts that first: "Start the pipeline, and merge when it passes". "Start the pipeline" in the same menu only starts it, also for a draft. If the pipeline was skipped, there are no jobs to start: "Start a new pipeline" makes a new one. Both name the jobs, and never start one that the pipeline can do without, like a deployment. The overview and the review then say `↻ auto-merge`, and the same key or menu cancels it. New commits cancel it too. They ask first, say if you have not reviewed all of it, and here `Enter` is no. Then it is checked once more that it is still ready and has no new commits. Whether commits are squashed and the branch is deleted is what is set in the merge request; on GitHub it takes the method you used last, the question says which. Merged from inside of a review, that closes like with `q`, but not while it has comments of yours that are only here.

"Close without merging" is in the same menu. It opens a window for a comment, which can stay empty: `Enter` posts the comment and closes the merge request, `Esc` does neither. The branch stays. A review closes with it, as after merging.

The terminal has to tell `Ctrl-Shift-d` from `Ctrl-d` (kitty keyboard protocol), else both hide the drafts, and `Ctrl-Shift-m` is `Enter`.

## GitLab and GitHub

The same keys do the same things. Where GitHub has no such thing, the plugin does what comes closest, and it also makes sense on the website:

| | GitLab | GitHub |
|---|---|---|
| Comment on a line far from any change | on the line | GitHub does not allow that. It is a comment on the file that starts with a link to the line; the plugin shows it on its line, also after new commits |
| Answer to a comment on the whole merge request | below it | another comment that starts with "Answer to" and a link; the plugin shows it below |
| Resolve such a comment | resolved | hidden as "resolved". Nobody has to, so open ones do not count in `merge:` |
| Delete the text somebody wrote when submitting a review | there is no such text | not possible, only changing or resolving it |
| Approve your own | if the project allows it | not possible |
| Start the pipeline, merge when it passes | yes, see [above](#can-it-be-merged) | not yet, only when the checks are done |

A project is on GitHub if its host is `github.com`, or starts with `github.` (GitHub Enterprise). If a checkout has a remote `upstream` on GitHub, its pull requests are used, because `origin` is your fork then. A review you started on the GitHub website and did not submit blocks new comments until you submit or discard it.

## Colors

Mixed from the active colorscheme, dark or light. A color that is too pale to read, like the yellow of many light themes, gets closer to the color of the text. To change one, set its group, for example `ReviewAdd`, `ReviewDelete`, `ReviewAddWord`, `ReviewDeleteWord`, `ReviewHeader` (path above a file), `ReviewHeaderLine`, `ReviewUnfolded`, `ReviewComment` (background of a comment in the `"box"` style), `ReviewCommentBorder`, `ReviewCommentAuthor`, `ReviewBadge` (a review is on) (all in `lua/better-review/colors.lua`). Do it on `ColorScheme`, because loading a colorscheme clears them:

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

## Thanks

To [tuicr](https://github.com/agavra/tuicr): the look of the review and many first ideas come from there. If you want a review tool that does not need Neovim, try it.
