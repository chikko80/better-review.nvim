# Own review tool on top of nvim: feature list

Source: the docs of tuicr 0.31.0 (https://github.com/agavra/tuicr), written down 2026-12-25.

⭐ = Claude's suggestion for the first version. **Not decided yet.**

Next: pick the features, then research how to build each one in nvim (easy, hard, not possible). Build nothing before a yes.

## Opening a review
1. ⭐ Open an MR by number or link
2. ⭐ List of open MRs, or only those waiting for my review
3. Review local changes or any commits, without an MR
4. ⭐ Pick which commits to see
5. Preselect only commits that are new since my last review
6. Continue a saved review

## Reading the changes
7. ⭐ All files in one long scroll
8. ⭐ Switch between one column and side by side
9. ⭐ Code colors, with changed words marked stronger
10. ⭐ Unfold hidden lines around a change
11. ⭐ Fold files; generated files start folded
12. Show only one file at a time
13. MR description on top
14. Ignore whitespace changes (tuicr: local changes only)
15. Line wrap, relative line numbers, minimal look

## Moving around
16. ⭐ File list on the side
17. ⭐ Jump to next/previous file or change
18. ⭐ Search in all changes
19. Popup to jump to a file
20. Show or hide files by pattern
21. Mouse

## Keeping track
22. ⭐ Mark a file as reviewed
23. Mark a single change as reviewed
24. ⭐ Marks are saved, and stay on unchanged files after new commits
25. Hide reviewed files, or jump to the next open one

## Comments
26. ⭐ Comment on a line or several lines
27. Comment on a file or the whole MR
28. Suggest a code change
29. ⭐ See the team's comments
30. List of all comments, jump to one
31. Comment types, like "issue" or "nit"

## Sending
32. ⭐ Send as comment, approve, or draft
33. Request changes
34. Switch the MR between draft and ready
35. Copy all comments as text for an AI agent
36. Let scripts and agents read or add comments

## Other
37. Open the file in the editor (nvim: already there)
38. 24 themes, and changeable keys (nvim: already there)
39. GitHub, 4 more hosts, jj and Mercurial (suggestion: skip)

## Not in tuicr, but wanted
40. ⭐ Follow code (`gd`)
41. ⭐ Open fast (tuicr took about 7 seconds on `!90`)
