# Feature list

Source: the docs of tuicr 0.31.0 (https://github.com/agavra/tuicr), written down 2026-12-25. The numbers are the ones of that list.

## First version (decided)

It should answer one question: does reading a merge request in nvim feel good?

- 1: Open a merge request by number or link
- 2: Pick from the list of open merge requests
- 7: All files in one long scroll
- 8: Side by side, or one column (`zs`)
- 9: Code colors, with changed words marked stronger
- 10: Show the whole file or only its changes: one key per file, the cursor stays on the same line. On a "lines hidden" row it shows just that part
- 16: File list on the side
- 17: Jump to next/previous file or change
- 18: Search in all changes
- 40: Follow code (`gd`), not in tuicr
- 41: Open fast (tuicr took about 7 seconds on a merge request with 31 files)

## Done after that

- 4: Pick which commits to see, always some in a row
- 5: Preselect only commits that are new since my last review
- 6: Continue a saved review: at the line where I stopped
- 11: Fold files; generated files start folded
- 12: Show only one file at a time
- 13: Description in a floating window (`D`), or also on top (a setting)
- 14: Ignore whitespace changes (`zw`)
- 22: Mark a file as reviewed
- 24: Marks are saved, and stay on unchanged files after new commits
- 26: Comment on a line or several lines
- 29: See the team's comments
- 32: Send comments at once or together as a review, approve
- 34: Switch a merge request between draft and ready, in the list (`Ctrl-Shift-d`)
- Merge one that is ready, in the list (`Ctrl-Shift-m`), not in tuicr's list
- 3: Review local changes without a merge request (`:Review local`): all that is not in the default branch, committed or not
- 35: Copy all comments as text for an AI agent
- Resolve comments, and open them again (`x`), not in tuicr's list
- Show whether it can be merged, or what is in the way, not in tuicr's list
- 30, one half: Jump to the next comment

## Later, in this order

1. Comments and approve. One way of writing comments, two places to send them: merge requests from other people get them on GitLab; merge requests from my own agents get them sent to an AI agent, which fixes them. How they reach the agent (clipboard, a file, or straight into its terminal pane) is not decided.
   - 36: Let scripts and agents read or add comments

## Not planned

- 15: Line wrap, relative line numbers, minimal look
- 19: Popup to jump to a file
- 20: Show or hide files by pattern
- 21: Mouse
- 23: Mark a single change as reviewed
- 25: Hide reviewed files, or jump to the next open one
- 27: Comment on a file or the whole merge request
- 28: Suggest a code change
- 30: List of all comments
- 31: Comment types, like "issue" or "nit"
- 33: Request changes
- 37: Open the file in the editor (nvim: already there)
- 38: 24 themes, and changeable keys (nvim: already there)
- 39: GitHub, 4 more hosts, jj and Mercurial
