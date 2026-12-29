# Feature list

Everything here works on GitLab and on GitHub; "merge request" means pull request too.

Source: the docs of tuicr 0.31.0 (https://github.com/agavra/tuicr), written down 2026-12-25. The numbers are the ones of that list.

## First version (decided)

It should answer one question: does reading a merge request in nvim feel good?

- 1: Open a merge request by number or link
- 2: Pick from the list of open merge requests. Now an overview in a buffer, grouped by the Claude Code session that made them, or of all projects (`:Review all`) (not in tuicr)
- 7: All files in one long scroll
- 8: Side by side, or one column (`\s`)
- 9: Code colors, with changed words marked stronger
- 10: Show the whole file or only its changes: one key per file, the cursor stays on the same line. On a "lines hidden" row it shows just that part
- 16: File list on the side
- 17: Jump to next/previous file or change
- 18: Search in all changes
- 40: Follow code (`gd`), not in tuicr. On a definition: what uses it
- 41: Open fast (tuicr took about 7 seconds on a merge request with 31 files)

## Done after that

- 4: Pick which commits to see, always some in a row
- 5: Preselect only commits that are new since my last review
- 6: Continue a saved review: at the line where I stopped
- 11: Fold files; generated files start folded
- 12: Show only one file at a time
- 13: Description in a floating window (`D`)
- 14: Ignore whitespace changes (`\w`)
- 22: Mark a file as reviewed
- 23: Mark a single change as reviewed (`m`)
- 25: Hide reviewed files (`\r`), or jump to the next open one (`]u`)
- 24: Marks are saved, and stay on unchanged files after new commits
- 26: Comment on a line or several lines
- 27: Comment on a file (`c` on its name) or the whole merge request (`C`)
- 29: See the team's comments
- 32: Send comments at once or together as a review, approve
- 34: Switch a merge request between draft and ready, in the list (`Ctrl-Shift-d`)
- Merge one that is ready, in the list (`Ctrl-Shift-m`) or in a review (`S`), not in tuicr's list
- On GitLab: merge when the pipeline passes, or cancel that (same keys), and start one that waits for a manual job, not in tuicr's list
- 3: Review local changes without a merge request (`:Review local`): all that is not in the default branch, committed or not
- 35, 36: Give comments to a running agent, which fixes them and answers (`S`). Copying them as text is gone, this replaces it
- In local changes: show only what changed since an agent was told, and look for changes when coming back to the tab (not in tuicr)
- Comment on whole files as they are, without a change (`:Review file`), not in tuicr's list
- Ask Claude (`a`) in a chat next to the code: it knows the whole merge request, and what you selected. `S` gives an answer to an agent that fixes it, not in tuicr's list
- Skip files where only comments changed (the setting `hide_comments`), not in tuicr's list
- Mark all changes that are the same with one key (`M`), not in tuicr's list
- Mark all files of one type, like `.md`, with one key (`M` on the name of one), not in tuicr's list
- Take back the last marks (`u`), not in tuicr's list
- Chapterize: Claude puts the files into chapters, and names suspicious spots (`\p`), not in tuicr's list
- Warn about removed tests and checks, and about new `unwrap()`, `unsafe` and ignored warnings (`]w`), not in tuicr's list
- Hide changes of code comments (the setting `hide_comments`), not in tuicr's list
- Close tests to one line (the setting `fold_tests`), not in tuicr's list
- Show only real code, without tests, docs, imports and comments (`\x`), not in tuicr's list
- Skip files that were only moved (the setting `skip_moved_files`), not in tuicr's list
- Resolve comments, and open them again (`x`), not in tuicr's list
- Show the file under the cursor of the file list, not in tuicr's list
- Merged and closed ones in the overview (`Ctrl-t`), not in tuicr's list
- Stacks: together in the overview, and a key to the next one (`]s`), not in tuicr's list
- Show whether it can be merged, or what is in the way, not in tuicr's list
- 38: Changeable keys (the setting `keys`)
- 39: GitLab and GitHub, with the same features
- 30: Jump to the next comment, list of all comments (`A`)

## Not planned

- 15: Line wrap, relative line numbers, minimal look
- 19: Popup to jump to a file (nvim: any file picker)
- 20: Show or hide files by pattern
- 21: Mouse
- 28: Suggest a code change
- 31: Comment types, like "issue" or "nit"
- 33: Request changes
- 37: Open the file in the editor (nvim: already there)
- 38: 24 themes (nvim: already there)
- 39: 4 more hosts, jj and Mercurial
