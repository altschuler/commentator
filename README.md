# commentator

Leave review comments on code in Emacs, see them inline, and copy some or all of them as one Markdown prompt for a coding agent.

You can comment on a line or region in a file buffer, or on a line in a Magit diff. A comment made in a diff goes on the matching line of the worktree file. Each comment keeps the code it was written on, so it follows that code when the file changes. If the code itself changes, the comment is flagged as stale.

Comments are stored outside the repository, in one file per git root under `~/.local/share/commentator/` (`$XDG_DATA_HOME/commentator`).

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
