;;; commentator-test.el --- Tests for commentator review comments -*- lexical-binding: t; -*-

(require 'ert)

(load (expand-file-name "../commentator.el"
                        (file-name-directory (or load-file-name buffer-file-name)))
      nil t)

(defmacro commentator-test--with-repo (&rest body)
  "Run BODY in a fresh git repository holding src/a.ts, visited in a buffer."
  (declare (indent 0))
  `(let* ((root (file-name-as-directory (make-temp-file "commentator" t)))
          (commentator-directory (make-temp-file "commentator-store" t))
          (default-directory root)
          (transient-mark-mode t))
     (unwind-protect
         (progn
           (call-process "git" nil nil nil "init" "-q")
           (make-directory "src")
           (with-temp-file "src/a.ts"
             (insert "const a = 1\nconst b = 2\nconst c = 3\nconst d = 4\nconst e = 5\n"))
           (with-current-buffer (find-file-noselect "src/a.ts")
             ,@body))
       (when-let* ((buffer (find-buffer-visiting (expand-file-name "src/a.ts" root))))
         (with-current-buffer buffer (set-buffer-modified-p nil))
         (kill-buffer buffer))
       (delete-directory commentator-directory t)
       (delete-directory root t))))

(defun commentator-test--goto-line (line)
  (goto-char (point-min))
  (forward-line (1- line)))

(defun commentator-test--comment-lines ()
  "Return the inline comments shown in the current buffer."
  (mapcar (lambda (overlay)
            (cons (line-number-at-pos (overlay-start overlay))
                  (substring-no-properties (overlay-get overlay 'after-string))))
          (seq-sort-by #'overlay-start #'<
                       (seq-filter (lambda (o) (overlay-get o 'commentator))
                                   (overlays-in (point-min) (point-max))))))

(ert-deftest commentator-copy-follows-moved-code-and-flags-changed-code ()
  (commentator-test--with-repo
    (commentator-test--goto-line 2)
    (set-mark (point))
    (commentator-test--goto-line 4)          ; like `V j' in evil: ends at bol
    (commentator-add "why two constants?")
    (commentator-test--goto-line 5)
    (commentator-add "rename e\nand document it")
    ;; Code moves down two lines, and the second comment's code changes.
    (goto-char (point-min))
    (insert "// header\n\n")
    (commentator-test--goto-line 7)
    (delete-region (point) (line-end-position))
    (insert "const e = 6")
    (commentator-copy)
    (should (equal (current-kill 0)
                   "Review comments:

1. src/a.ts:4-5
```ts
const b = 2
const c = 3
```
why two constants?

2. src/a.ts:5 (stale: this code changed after the comment; the snippet is the old code)
```ts
const e = 5
```
rename e
and document it
"))
    ;; Comments are stored outside the repository.
    (should (equal (shell-command-to-string "git status --porcelain")
                   "?? src/\n"))
    (should (equal (directory-files commentator-directory nil "\\.eld\\'")
                   (list (concat (string-replace "/" "!" (directory-file-name root))
                                 ".eld"))))))

(ert-deftest commentator-shows-comments-inline-and-clears-them ()
  (commentator-test--with-repo
    (commentator-test--goto-line 3)
    (commentator-add "first")
    (commentator-test--goto-line 1)
    (commentator-add "second")
    (should (equal (commentator-test--comment-lines)
                   '((1 . "\n▍ second") (3 . "\n▍ first"))))
    (commentator-test--goto-line 3)
    (commentator-delete)
    (should (equal (commentator-test--comment-lines) '((1 . "\n▍ second"))))
    (cl-letf (((symbol-function 'y-or-n-p) #'always))
      (commentator-clear-all))
    (should (null (commentator-test--comment-lines)))
    (should-not (directory-files commentator-directory nil "\\.eld\\'"))))

;;; commentator-test.el ends here
