---
name: better-review-comments
description: Writes comments on lines of a GitLab merge request or GitHub pull request, for the user to read in better-review.nvim. Local ones that only the user sees, or posted ones that everyone sees. Use when the user wants something marked, explained or pointed out in the diff, for example "add local comments where each bug is fixed", "comment the risky lines of !42", "post these findings on the PR".
---

# Comments on a merge request

The user reads the merge request in Neovim, with better-review.nvim. You put comments on its lines, so they find what they asked for without searching.

## Local or posted

- **Local** is the default: the comments are only on this computer, in the user's review.
- **Posted** (`--post`): everyone sees them, and they are posted as the user. Only if the user asked in this conversation to post them, or to put them on GitLab or GitHub. "Add comments" alone means local. Each one starts with `CLAUDE: `, the script adds that.

## Steps

1. Find the merge request: the one the user names, or else that of the branch you are on (`glab mr view`, `gh pr view`). The comments go on its newest pushed commit. If you have commits that are not pushed, tell the user; do not push for this.
2. Read its diff, and pick the lines. Put each comment where the thing happens: on the line that fixes the bug, not on the top of the file. If one thing is in several places, comment on each and say so ("Bug 3, place 2 of 2"). If something has no line in the diff, do not put it on a random one: tell the user.
3. Find the script. It is in the plugin:

   ```sh
   nvim --headless -c 'lua io.write(require("better-review.agents").PLUGIN .. "/comment.lua")' -c 'qa!'
   ```

   If that fails, the plugin is not installed or too old: say so and stop.
4. Run it in a checkout of the project, with all comments at once:

   ```sh
   nvim --clean --headless -l /path/to/comment.lua 42 <<'EOF_COMMENTS'
   [
     { "path": "src/cart.lua", "line": 31, "code": "if total >= limit then", "body": "Bug 1 of 10: a total equal to the limit was let through. Now it is refused." },
     { "path": "src/cart.lua", "line": 12, "side": "old", "code": "retry()", "body": "Bug 2 of 10: this ran twice. It is gone now." }
   ]
   EOF_COMMENTS
   ```

   `42` can also be the link. To post them: `--post 42`.
5. If it says that a comment is wrong, nothing was written: correct it and run it again with all. If posting stops in the middle, it says how many are posted: send only the rest.
6. Tell the user how many there are, whether they are local or posted, and what you could not place. Local ones show up by themselves in an open review.

Do not run it twice with the same comments: they would be there twice. You cannot change or delete them, the user can.

## Fields

- `path`: the file, from the root of the repository. For a renamed file the new name. Without a path the comment is about the whole merge request.
- `line`: the line number in the new file, or with `"side": "old"` that of a removed line in the old file. It has to be in the diff: changed, or at most 3 lines away from a change. Without a line the comment is about the whole file.
- `code`: what that line says. The script compares it, so that no comment lands on the wrong line.
- `from`: the first line, if it is about several. `line` is the last one then, and `code` is about `line`.
- `body`: the text.

## The text

One to three short sentences, in plain words: what this is, what was wrong, what is different now. If there are several of a kind, number them ("Bug 3 of 10"). Do not repeat what the code says.
