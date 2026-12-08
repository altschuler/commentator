;;; commentator.el --- Inline review comments to hand to agents -*- lexical-binding: t; -*-

;; Leave review comments on lines or regions of files (or of Magit diffs),
;; see them inline in file buffers, and copy some or all of them as one
;; Markdown prompt for an agent.
;;
;; Comments live outside the repository, in one file per git root under
;; `commentator-directory'.  Each comment keeps the code it was written on,
;; so when the file changes it is re-anchored to that code, or flagged as
;; stale when the code itself changed.

(require 'seq)
(require 'subr-x)
(require 'xdg)
(require 'text-property-search)

(declare-function magit-diff-visit-file--noselect "magit-diff" (&optional goto-file))
(declare-function magit-diff--hunk-section "magit-diff" ())

(defgroup commentator nil
  "Inline review comments to hand to agents."
  :group 'tools)

(defface commentator-region-face
  '((t :background "#3a3150" :extend t))
  "Face for code that has a review comment.")

(defface commentator-comment-face
  '((t :foreground "#f1fa8c" :slant italic))
  "Face for review comment text shown inline.")

(defface commentator-stale-face
  '((t :foreground "#ffb86c" :slant italic))
  "Face for review comments whose code has changed.")

(defvar commentator-directory (expand-file-name "commentator" (xdg-data-home))
  "Directory holding one review comment file per git repository.")

(defvar-local commentator--list-root nil
  "Git root whose comments this list shows.")

(defvar-local commentator--list-comments nil
  "Comments shown in this list.")

(defvar-local commentator--marked nil
  "Ids of the comments marked in this list.")

;;; Store

(defun commentator--find-root ()
  "Return the git root of `default-directory', or nil."
  (when-let* ((root (locate-dominating-file default-directory ".git")))
    (file-name-as-directory (expand-file-name root))))

(defun commentator--root ()
  "Return the git root of `default-directory', or signal a user error."
  (or (commentator--find-root)
      (user-error "Commentator: not inside a git repository")))

(defun commentator--store-file (root)
  "Return the file holding ROOT's comments, named after ROOT's path."
  (expand-file-name (concat (string-replace "/" "!" (directory-file-name root))
                            ".eld")
                    commentator-directory))

(defun commentator--read (root)
  "Return the review comments stored for ROOT."
  (let ((file (commentator--store-file root)))
    (when (file-exists-p file)
      (with-temp-buffer
        (insert-file-contents file)
        (goto-char (point-min))
        (condition-case nil
            (read (current-buffer))
          (end-of-file nil))))))

(defun commentator--write (root comments)
  "Store COMMENTS for ROOT, deleting the file when there are none."
  (let ((file (commentator--store-file root)))
    (if (null comments)
        (when (file-exists-p file)
          (delete-file file))
      (make-directory commentator-directory t)
      (let ((coding-system-for-write 'utf-8)
            (print-escape-newlines t)
            (print-length nil)
            (print-level nil))
        (with-temp-file file
          (insert ";; -*- mode: lisp-data -*-\n"
                  ";; Review comments on " root " written by commentator.el.\n"
                  "(\n")
          (dolist (comment comments)
            (prin1 comment (current-buffer))
            (insert "\n"))
          (insert ")\n"))))))

(defun commentator--update (root fn)
  "Store (FN COMMENTS) as ROOT's comments, refresh its buffers, return them."
  (let* ((old (commentator--read root))
         (new (funcall fn old)))
    (unless (equal old new)
      (commentator--write root new))
    (dolist (buffer (buffer-list))
      (with-current-buffer buffer
        (cond
         ((derived-mode-p 'commentator-list-mode)
          (when (equal commentator--list-root root)
            (commentator--list-render new)))
         ((and buffer-file-name
               (string-prefix-p root (expand-file-name buffer-file-name)))
          (commentator--show root new)))))
    new))

(defun commentator--with (comment &rest properties)
  "Return a copy of COMMENT with PROPERTIES set."
  (let ((copy (copy-sequence comment)))
    (while properties
      (setq copy (plist-put copy (pop properties) (pop properties))))
    copy))

(defun commentator--id-filter (ids)
  "Return a predicate for comments whose id is in IDS."
  (lambda (comment) (memq (plist-get comment :id) ids)))

;;; Anchoring

(defun commentator--lines-text (start end)
  "Return the text of lines START through END of the current buffer."
  (save-excursion
    (save-restriction
      (widen)
      (goto-char (point-min))
      (forward-line (1- start))
      (let ((beg (point)))
        (forward-line (- end start))
        (buffer-substring-no-properties beg (line-end-position))))))

(defun commentator--anchor (comment)
  "Return (START . END), the lines of COMMENT's code in the current buffer.
Use the stored lines while they still hold the code, otherwise the
occurrence of the code nearest to them.  Return nil when the code is gone."
  (let* ((line (plist-get comment :line))
         (end (plist-get comment :end-line))
         (snippet (plist-get comment :snippet))
         (case-fold-search nil)
         best)
    (cond
     ((equal (commentator--lines-text line end) snippet)
      (cons line end))
     ((string-blank-p snippet) nil)
     (t
      (save-excursion
        (save-restriction
          (widen)
          (goto-char (point-min))
          (while (search-forward snippet nil t)
            (let ((start (match-beginning 0)))
              (when (and (eolp)
                         (save-excursion (goto-char start) (bolp)))
                (let ((found (line-number-at-pos start)))
                  (when (or (null best)
                            (< (abs (- found line)) (abs (- best line))))
                    (setq best found))))
              (goto-char (1+ start))))))
      (and best (cons best (+ best (- end line))))))))

(defun commentator--in-file (root file fn)
  "Call FN in a buffer holding ROOT's FILE, preferring a visiting buffer.
Return nil when the file is gone."
  (let* ((path (expand-file-name file root))
         (buffer (find-buffer-visiting path)))
    (cond
     (buffer (with-current-buffer buffer (funcall fn)))
     ((file-readable-p path)
      (with-temp-buffer
        (insert-file-contents path)
        (funcall fn))))))

(defun commentator--resolve (root comments)
  "Return COMMENTS moved to where their code is now, stale ones flagged."
  (mapcar (lambda (comment)
            (if-let* ((anchor (commentator--in-file
                              root (plist-get comment :file)
                              (lambda () (commentator--anchor comment)))))
                (commentator--with comment :line (car anchor)
                                   :end-line (cdr anchor) :stale nil)
              (commentator--with comment :stale t)))
          comments))

(defun commentator--resolve-all (root)
  "Re-anchor and store all of ROOT's comments, and return them."
  (commentator--update root (lambda (comments)
                              (commentator--resolve root comments))))

;;; Inline display

(defun commentator--show (&optional root comments)
  "Show the review comments on this buffer's file inline.
ROOT and COMMENTS default to the buffer's repository and its stored comments."
  (save-restriction
    (widen)
    (remove-overlays (point-min) (point-max) 'commentator t))
  (when-let* ((file buffer-file-name)
              ((not (file-remote-p file)))
              (root (or root (commentator--find-root))))
    (let ((relative (file-relative-name file root)))
      (dolist (comment (or comments (commentator--read root)))
        (when (equal (plist-get comment :file) relative)
          (commentator--add-overlay comment (commentator--anchor comment)))))))

(defun commentator--add-overlay (comment anchor)
  "Show COMMENT on the lines in ANCHOR, or as stale at its stored line."
  (save-excursion
    (save-restriction
      (widen)
      (let* ((start (if anchor (car anchor) (plist-get comment :line)))
             (end (if anchor (cdr anchor) start))
             (face (if anchor 'commentator-comment-face 'commentator-stale-face))
             (beg (progn (goto-char (point-min))
                         (forward-line (1- start))
                         (point)))
             (indent (make-string (current-indentation) ?\s))
             (overlay (progn (forward-line (- end start))
                             (make-overlay beg (line-end-position) nil nil t)))
             (lines (split-string (plist-get comment :text) "\n")))
        (when (not anchor)
          (setcar lines (concat "[stale: code changed] " (car lines))))
        (overlay-put overlay 'commentator t)
        (overlay-put overlay 'commentator-id (plist-get comment :id))
        (when anchor
          (overlay-put overlay 'face 'commentator-region-face))
        (overlay-put
         overlay 'after-string
         (concat (propertize "\n" 'cursor t
                             'face (and anchor 'commentator-region-face))
                 (mapconcat (lambda (line)
                              (concat indent
                                      (propertize "▍ " 'face '(:foreground "#bd93f9"))
                                      (propertize line 'face face)))
                            lines "\n")))))))

(add-hook 'find-file-hook #'commentator--show)
(add-hook 'after-revert-hook #'commentator--show)

;;; Commands

(defun commentator--read-text (prompt &optional initial)
  "Read a non-empty comment with PROMPT and INITIAL text."
  (let ((text (string-trim (read-string prompt initial))))
    (when (string-empty-p text)
      (user-error "Empty comment"))
    text))

(defun commentator--diff-target (pos)
  "Return (BUFFER LINE) of the worktree file line shown at POS in a diff."
  (save-excursion
    (goto-char pos)
    (pcase-let ((`(,buffer ,file-pos) (magit-diff-visit-file--noselect t)))
      (unless file-pos
        (user-error "Put point on a line of a diff hunk"))
      (list buffer (with-current-buffer buffer
                     (save-restriction (widen) (line-number-at-pos file-pos)))))))

(defun commentator--target ()
  "Return (BUFFER START-LINE END-LINE) for the region or the line at point.
In a Magit diff, return the worktree file and its lines."
  (let* ((region (use-region-p))
         (beg (if region (region-beginning) (point)))
         (end (if region (max beg (1- (region-end))) (point))))
    (if (and (derived-mode-p 'magit-mode)
             (fboundp 'magit-diff--hunk-section)
             (magit-diff--hunk-section))
        (pcase-let ((`(,buffer ,start) (commentator--diff-target beg))
                    (`(,end-buffer ,end-line) (commentator--diff-target end)))
          (unless (eq buffer end-buffer)
            (user-error "The region spans more than one file"))
          (list buffer start (max start end-line)))
      (unless buffer-file-name
        (user-error "Not visiting a file or a diff"))
      (list (current-buffer) (line-number-at-pos beg) (line-number-at-pos end)))))

(defun commentator--location (comment)
  "Return COMMENT's file and lines, such as \"src/a.ts:4-5\"."
  (let ((line (plist-get comment :line))
        (end (plist-get comment :end-line)))
    (format (if (= line end) "%s:%d" "%s:%d-%d")
            (plist-get comment :file) line end)))

(defun commentator-add (text)
  "Add review comment TEXT on the region or the line at point.
In a Magit diff, the comment goes on the matching lines of the worktree file."
  (interactive (list (commentator--read-text "Review comment: ")))
  (pcase-let ((`(,buffer ,start ,end) (commentator--target)))
    (deactivate-mark)
    (with-current-buffer buffer
      (let* ((root (commentator--root))
             (comment (list :file (file-relative-name buffer-file-name root)
                            :line start :end-line end
                            :snippet (commentator--lines-text start end)
                            :text text
                            :time (format-time-string "%FT%T%z"))))
        (commentator--update
         root
         (lambda (comments)
           (let ((id (1+ (apply #'max 0 (mapcar (lambda (c) (plist-get c :id))
                                                comments)))))
             (append comments (list (cons :id (cons id comment)))))))
        (message "Commented on %s" (commentator--location comment))))))

(defun commentator--id-at-point ()
  "Return the id of the review comment on the current line."
  (or (seq-some (lambda (overlay) (overlay-get overlay 'commentator-id))
                (overlays-in (line-beginning-position) (line-end-position)))
      (user-error "No review comment on this line")))

(defun commentator--edit (root id)
  "Read new text for ROOT's comment ID and store it."
  (let* ((comment (seq-find (lambda (c) (equal (plist-get c :id) id))
                            (commentator--read root)))
         (text (commentator--read-text "Review comment: "
                                       (plist-get comment :text))))
    (commentator--update
     root (lambda (comments)
            (mapcar (lambda (c)
                      (if (equal (plist-get c :id) id)
                          (commentator--with c :text text)
                        c))
                    comments)))))

(defun commentator--delete (root ids)
  "Delete ROOT's comments whose id is in IDS."
  (commentator--update
   root (lambda (comments)
          (seq-remove (commentator--id-filter ids) comments))))

(defun commentator-edit ()
  "Edit the review comment on the current line."
  (interactive)
  (commentator--edit (commentator--root) (commentator--id-at-point)))

(defun commentator-delete ()
  "Delete the review comment on the current line."
  (interactive)
  (commentator--delete (commentator--root) (list (commentator--id-at-point)))
  (message "Review comment deleted"))

(defun commentator-clear-all ()
  "Delete all review comments in this repository."
  (interactive)
  (let* ((root (commentator--root))
         (count (length (commentator--read root))))
    (when (and (> count 0)
               (y-or-n-p (format "Clear all %d review comment%s? "
                                 count (if (= count 1) "" "s"))))
      (commentator--update root #'ignore)
      (message "Review comments cleared"))))

(defun commentator--sorted (comments)
  "Return COMMENTS ordered by file, then line."
  (sort (copy-sequence comments)
        (lambda (a b)
          (if (equal (plist-get a :file) (plist-get b :file))
              (< (plist-get a :line) (plist-get b :line))
            (string< (plist-get a :file) (plist-get b :file))))))

(defun commentator--format (comments)
  "Return COMMENTS as one Markdown prompt."
  (concat
   "Review comments:\n"
   (mapconcat
    (lambda (pair)
      (let ((comment (cdr pair)))
        (format "\n%d. %s%s\n```%s\n%s\n```\n%s\n"
                (car pair)
                (commentator--location comment)
                (if (plist-get comment :stale)
                    " (stale: this code changed after the comment; the snippet is the old code)"
                  "")
                (or (file-name-extension (plist-get comment :file)) "text")
                (plist-get comment :snippet)
                (plist-get comment :text))))
    (seq-map-indexed (lambda (comment index) (cons (1+ index) comment))
                     comments)
    "")))

(defun commentator-copy (&optional ids)
  "Copy all review comments, or those whose id is in IDS, as one prompt.
Comments stay until you delete or clear them."
  (interactive)
  (let* ((comments (commentator--resolve-all (commentator--root)))
         (selected (commentator--sorted
                    (if ids
                        (seq-filter (commentator--id-filter ids) comments)
                      comments)))
         (count (length selected)))
    (when (= count 0)
      (user-error "No review comments"))
    (kill-new (commentator--format selected))
    (message "Copied %d review comment%s" count (if (= count 1) "" "s"))))

;;; Comment list

(defconst commentator--list-keys
  '(("RET" . "visit") ("m" . "mark") ("u" . "unmark") ("U" . "unmark all")
    ("y" . "copy marked/all") ("e" . "edit") ("d" . "delete")
    ("D" . "clear all") ("gr" . "refresh") ("q" . "quit"))
  "Keys shown at the top of the comment list.")

(defvar-keymap commentator-list-mode-map
  :parent special-mode-map
  "RET" #'commentator-list-visit
  "m" #'commentator-list-mark
  "u" #'commentator-list-unmark
  "U" #'commentator-list-unmark-all
  "y" #'commentator-list-copy
  "e" #'commentator-list-edit
  "d" #'commentator-list-delete
  "D" #'commentator-clear-all)

(define-derived-mode commentator-list-mode special-mode "Commentator"
  "List of review comments, grouped by file."
  (setq truncate-lines t
        revert-buffer-function
        (lambda (&rest _) (commentator--resolve-all commentator--list-root))
        mode-line-format
        (concat " "
                (mapconcat (lambda (binding)
                             (concat (propertize (car binding) 'face
                                                 '(:inherit font-lock-keyword-face
                                                   :weight bold))
                                     " "
                                     (propertize (cdr binding) 'face 'shadow)))
                           commentator--list-keys "  ")))
  (hl-line-mode))

(defun commentator--icon (name fallback face)
  "Return the nerd icon NAME in FACE, or FALLBACK without nerd-icons."
  (if (fboundp 'nerd-icons-mdicon)
      (nerd-icons-mdicon name :face face)
    (propertize fallback 'face face)))

(defun commentator--list-title (comments)
  "Return the title line of a list showing COMMENTS."
  (let ((count (length comments))
        (marked (length commentator--marked)))
    (concat " "
            (commentator--icon "nf-md-comment_text_multiple_outline" "#"
                               'font-lock-keyword-face)
            " "
            (propertize "Review comments" 'face '(:inherit font-lock-keyword-face
                                                  :weight bold))
            (propertize
             (concat "  "
                     (file-name-nondirectory (directory-file-name commentator--list-root))
                     (format " · %d comment%s" count (if (= count 1) "" "s"))
                     (if (> marked 0) (format " · %d marked" marked) ""))
             'face 'shadow)
            "\n")))

(defun commentator--list-heading (file count)
  "Return the heading line for FILE, which has COUNT comments."
  (concat "\n  "
          (if (fboundp 'nerd-icons-icon-for-file)
              (concat (nerd-icons-icon-for-file file) " ")
            "")
          (propertize (or (file-name-directory file) "") 'face 'shadow)
          (propertize (file-name-nondirectory file) 'face 'bold)
          (propertize (format "  %d" count) 'face 'shadow)
          "\n"))

(defun commentator--list-row (comment)
  "Return the lines showing COMMENT in the list."
  (let* ((id (plist-get comment :id))
         (stale (plist-get comment :stale))
         (line (plist-get comment :line))
         (end (plist-get comment :end-line))
         (lines (format (if (= line end) "L%d" "L%d-%d") line end)))
    (propertize
     (concat "    "
             (if (memq id commentator--marked)
                 (commentator--icon "nf-md-checkbox_marked" "[x]" 'success)
               (commentator--icon "nf-md-checkbox_blank_outline" "[ ]" 'shadow))
             "  "
             (propertize (string-pad lines 9)
                         'face (if stale 'warning 'font-lock-constant-face))
             (if stale
                 (concat (commentator--icon "nf-md-alert_outline" "!" 'warning)
                         (propertize " stale  " 'face 'warning))
               "")
             (propertize (string-replace "\n" (concat "\n" (make-string 16 ?\s))
                                         (plist-get comment :text))
                         'face (and stale 'shadow))
             "\n")
     'commentator-id id)))

(defun commentator--list-id-at-point ()
  "Return the id of the comment at point in the list, or nil."
  (get-text-property (point) 'commentator-id))

(defun commentator--list-next ()
  "Move to the next comment in the list, if there is one."
  (when-let* ((match (text-property-search-forward
                      'commentator-id (commentator--list-id-at-point)
                      (lambda (current value) (and value (not (eq current value)))))))
    (goto-char (prop-match-beginning match))))

(defun commentator--list-render (comments)
  "Show COMMENTS in this list grouped by file, keeping point on its comment."
  (let ((id (commentator--list-id-at-point))
        (line (line-number-at-pos))
        (inhibit-read-only t)
        file)
    (setq commentator--list-comments comments
          commentator--marked (seq-filter
                               (lambda (id) (seq-find (commentator--id-filter (list id))
                                                      comments))
                               commentator--marked))
    (erase-buffer)
    (insert (commentator--list-title comments))
    (if (null comments)
        (insert "\n    " (propertize "No review comments. Add one with SPC r a in a file or a Magit diff."
                                     'face 'shadow)
                "\n")
      (dolist (comment (commentator--sorted comments))
        (unless (equal file (plist-get comment :file))
          (setq file (plist-get comment :file))
          (insert (commentator--list-heading
                   file (seq-count (lambda (c) (equal (plist-get c :file) file))
                                   comments))))
        (insert (commentator--list-row comment))))
    (goto-char (point-min))
    (if-let* ((match (and id (text-property-search-forward 'commentator-id id t))))
        (goto-char (prop-match-beginning match))
      (forward-line (1- line))
      ;; The comment at point is gone: go to the next one, else the last.
      (unless (or (commentator--list-id-at-point)
                  (commentator--list-next))
        (when-let* ((match (text-property-search-backward
                            'commentator-id nil (lambda (_ value) value))))
          (goto-char (prop-match-beginning match)))))
    (dolist (window (get-buffer-window-list nil nil t))
      (set-window-point window (point)))))

(defun commentator-list ()
  "List this repository's review comments."
  (interactive)
  (let* ((root (commentator--root))
         (buffer (get-buffer-create
                  (format "*commentator: %s*"
                          (file-name-nondirectory (directory-file-name root))))))
    (with-current-buffer buffer
      ;; Set the mode up afresh, so a buffer left by an older version of
      ;; this file works too, but keep the marks.
      (let ((marked commentator--marked))
        (commentator-list-mode)
        (setq commentator--marked marked))
      (setq default-directory root
            commentator--list-root root)
      (revert-buffer))
    (pop-to-buffer buffer)))

(defun commentator--list-id ()
  "Return the id of the comment on this line of the list."
  (or (commentator--list-id-at-point)
      (user-error "No review comment on this line")))

(defun commentator-list-visit ()
  "Visit the code of the comment on this line."
  (interactive)
  (let* ((id (commentator--list-id))
         (comment (seq-find (commentator--id-filter (list id))
                            commentator--list-comments))
         (path (expand-file-name (plist-get comment :file) commentator--list-root)))
    (unless (file-exists-p path)
      (user-error "%s no longer exists" (plist-get comment :file)))
    (pop-to-buffer (find-file-noselect path))
    (widen)
    (goto-char (point-min))
    (forward-line (1- (plist-get comment :line)))
    (back-to-indentation)))

(defun commentator--list-set-mark (marked)
  "Mark the comment on this line when MARKED, else unmark it, and move on."
  (let ((id (commentator--list-id)))
    (setq commentator--marked (delq id commentator--marked))
    (when marked
      (push id commentator--marked))
    (commentator--list-render commentator--list-comments)
    (commentator--list-next)))

(defun commentator-list-mark ()
  "Mark the comment on this line for copying."
  (interactive)
  (commentator--list-set-mark t))

(defun commentator-list-unmark ()
  "Unmark the comment on this line."
  (interactive)
  (commentator--list-set-mark nil))

(defun commentator-list-unmark-all ()
  "Unmark all comments."
  (interactive)
  (setq commentator--marked nil)
  (commentator--list-render commentator--list-comments))

(defun commentator-list-copy ()
  "Copy the marked comments, or all comments when none are marked."
  (interactive)
  (commentator-copy commentator--marked))

(defun commentator-list-edit ()
  "Edit the comment on this line."
  (interactive)
  (commentator--edit commentator--list-root (commentator--list-id)))

(defun commentator-list-delete ()
  "Delete the marked comments, or the comment on this line."
  (interactive)
  (let ((ids (or commentator--marked (list (commentator--list-id)))))
    (when (or (null (cdr ids))
              (y-or-n-p (format "Delete %d marked review comments? " (length ids))))
      (commentator--delete commentator--list-root ids))))

(provide 'commentator)
;;; commentator.el ends here
