# commentator

Leave review comments on code in Emacs, see them inline, and copy some or all of them as one Markdown prompt for a coding agent.

You can comment on a line or region in a file buffer, or on a line in a Magit diff. A comment made in a diff goes on the matching line of the worktree file. Each comment keeps the code it was written on, so it follows that code when the file changes. If the code itself changes, the comment is flagged as stale.

Comments are stored outside the repository, in one file per git root under `~/.local/share/commentator/` (`$XDG_DATA_HOME/commentator`).

## Build your own

Instead of installing this one, you can have your coding agent build a version that fits your own setup. Paste this prompt into it and change the details you want different:

````text
Build me an Emacs package called commentator for reviewing code and handing my review comments to a coding agent. I read changes in Magit and open files to look closer. I want to leave comments as I read, then paste some or all of them into the agent as one prompt, instead of copying each snippet to the agent by hand.

What it does:

- Add a comment on the active region or the current line, in a file buffer or in a Magit diff. A comment made in a diff goes on the matching line of the worktree file; Magit's own diff-to-file line mapping does this.
- Show comments inline in file buffers: tint the commented lines and put the comment text on its own lines below them, indented like the code. Show them when a file is opened or reverted, and refresh open buffers whenever comments change.
- Edit or delete the comment on the current line. Clear all comments in the repository after asking.
- Copy all comments to the kill ring as one Markdown prompt, sorted by file and then line. Each comment becomes a numbered item with the location, the code in a fenced block tagged with the file extension, and the comment text, like this:

  Review comments:

  1. src/auth.ts:4-5
  ```ts
    const user = await db.users.find(id)
    if (!user) return null
  ```
  should this throw instead?

- A list buffer of the repository's comments, grouped under file headings and ordered by line, with nerd-icons when they are available and theme faces so it matches the rest of Emacs. Keys: RET visits the comment's code, m and u mark and unmark, U unmarks all, y copies the marked comments (all when none are marked), e edits, d deletes the marked comments or the current one, D clears all, gr refreshes, q quits. Show these keys in the list window's mode line.
- Comments stay until I delete or clear them; copying never removes them.

Storage: one file per git root under $XDG_DATA_HOME/commentator (~/.local/share/commentator), named after the root's path. Never write inside the repository, and never touch .gitignore or .git/info/exclude.

Each comment stores its file relative to the git root, its line range, the code on those lines, its text, and when it was made. When the file has changed, move the comment to the nearest exact occurrence of its stored code. When that code is gone, keep the comment at its old line and mark it stale, both inline and in the copied prompt.

Bind the commands under SPC r in my Doom Emacs config, or under a prefix of your choice in plain Emacs.

Write ERT tests for comments following moved code, stale comments in the copied prompt, and showing, deleting, and clearing comments inline. Run them in batch Emacs, make the file byte-compile without warnings, and look at the inline comments and the list in a real Emacs session before you finish. Keep any test data out of the real comment directory.
````

## Install

Requires Emacs 29 or newer. Magit is optional and only needed for commenting in diffs.

With Doom Emacs, load it from a local checkout in `config.el` and bind the commands:

```elisp
(load! "commentator" "~/dev/commentator")

(map! :leader
      (:prefix ("r" . "review comments")
       :desc "Add comment" "a" #'commentator-add
       :desc "Edit comment" "e" #'commentator-edit
       :desc "Delete comment" "d" #'commentator-delete
       :desc "Clear all comments" "D" #'commentator-clear-all
       :desc "List comments" "l" #'commentator-list
       :desc "Copy all comments" "y" #'commentator-copy))

(map! :map commentator-list-mode-map
      :n "RET" #'commentator-list-visit
      :n "m" #'commentator-list-mark
      :n "u" #'commentator-list-unmark
      :n "U" #'commentator-list-unmark-all
      :n "y" #'commentator-list-copy
      :n "e" #'commentator-list-edit
      :n "d" #'commentator-list-delete
      :n "D" #'commentator-clear-all
      :n "gr" #'revert-buffer
      :n "q" #'quit-window)
```

In plain Emacs, add the directory to `load-path` and `(require 'commentator)`. The list buffer binds the same keys without Evil.

## Commands

| Command | Action |
|---|---|
| `commentator-add` | Comment on the region or the current line, in a file or a Magit diff |
| `commentator-edit` | Edit the comment on the current line |
| `commentator-delete` | Delete the comment on the current line |
| `commentator-clear-all` | Delete all comments in the repository |
| `commentator-copy` | Copy all comments as one Markdown prompt |
| `commentator-list` | List comments grouped by file; mark some and copy only those |

Copied comments look like this:

````markdown
Review comments:

1. src/auth.ts:4-5
```ts
  const user = await db.users.find(id)
  if (!user) return null
```
should this throw instead?
````

## Tests

```sh
emacs --batch -l ert -l test/commentator-test.el -f ert-run-tests-batch-and-exit
```
