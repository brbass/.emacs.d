;;; claude-dashboard.el --- Claude Code sessions at a glance  -*- lexical-binding: t -*-
;; Reads ~/.claude/status/*.json, written by ~/.claude/hooks/claude-status.py.
(require 'tabulated-list)
(require 'seq)
(require 'subr-x)
(declare-function vterm "vterm")
(declare-function vterm-send-string "vterm")
(declare-function vterm-send-return "vterm")

(defvar claude-status-dir (expand-file-name "~/.claude/status/"))
(defvar claude-default-directory "/fsx/users/brody/artemia/")
(defvar claude-quiet-seconds 900 "A working session whose transcript is older than this shows as quiet.")
(defvar claude-forget-seconds 86400 "Ended or gone sessions older than this are hidden.")
(defconst claude--order '("needs-you" "idle" "quiet" "waiting" "working" "gone" "ended"))
(defvar claude--mode-line "")
(put 'claude--mode-line 'risky-local-variable t)
(defvar claude--timer nil)
(defvar claude-dashboard-local-only t
  "Non-nil: list only sessions running in this Emacs's vterms.  `a' in the dashboard toggles.")
(defvar server-name)

(defun claude--local-p (r)
  "Non-nil if session R runs in a vterm of this Emacs."
  (and (boundp 'server-name) (equal (alist-get 'emacs r) server-name)))

(defun claude--age (since) (- (float-time) (or since 0)))

(defun claude--fix-state (r)
  "Mark dead sessions gone and long-silent working ones quiet."
  (let ((st (alist-get 'state r)) (pid (alist-get 'pid r)) (tr (alist-get 'transcript r)))
    (cond ((and (not (equal st "ended")) (equal (alist-get 'host r) (system-name))
                (numberp pid) (not (file-exists-p (format "/proc/%d" pid))))
           (setf (alist-get 'state r) "gone"))
          ((and (equal st "working") tr (file-exists-p tr)
                (> (float-time (time-since (file-attribute-modification-time (file-attributes tr))))
                   claude-quiet-seconds))
           (setf (alist-get 'state r) "quiet")))))

(defun claude--records ()
  "One record per session name (the newest), needs-you first, longest waiting first."
  (let ((by (make-hash-table :test 'equal)))
    (dolist (f (and (file-directory-p claude-status-dir)
                    (directory-files claude-status-dir t "\\.json\\'")))
      (when-let* ((r (ignore-errors (with-temp-buffer (insert-file-contents f)
                                      (json-parse-buffer :object-type 'alist :null-object nil))))
                  (name (alist-get 'name r)))
        (claude--fix-state r)
        (unless (or (and claude-dashboard-local-only (not (claude--local-p r)))
                    (and (member (alist-get 'state r) '("ended" "gone"))
                     (> (claude--age (alist-get 'since r)) claude-forget-seconds)))
          (let ((o (gethash name by)))
            (when (or (null o) (> (or (alist-get 'ts r) 0) (or (alist-get 'ts o) 0)))
              (puthash name r by))))))
    (sort (hash-table-values by)
          (lambda (a b)
            (let ((x (or (seq-position claude--order (alist-get 'state a)) 9))
                  (y (or (seq-position claude--order (alist-get 'state b)) 9)))
              (if (= x y) (< (or (alist-get 'since a) 0) (or (alist-get 'since b) 0)) (< x y)))))))

(defun claude--fmt-age (since)
  (let ((s (claude--age since)))
    (cond ((< s 60) "now") ((< s 3600) (format "%dm" (/ s 60)))
          ((< s 86400) (format "%dh" (/ s 3600))) (t (format "%dd" (/ s 86400))))))

(defun claude-dashboard--entries ()
  (mapcar (lambda (r)
            (let ((st (alist-get 'state r)) (bg (alist-get 'bg r)))
              (list r (vector (propertize st 'face (pcase st ("needs-you" 'error) ("idle" 'warning)
                                                     ("working" 'success) (_ 'shadow)))
                              (alist-get 'name r) (claude--fmt-age (alist-get 'since r))
                              (if (and (numberp bg) (> bg 0)) (number-to-string bg) "")
                              (or (alist-get 'note r) "")))))
          (claude--records)))

(define-derived-mode claude-dashboard-mode tabulated-list-mode "Claude"
  "Claude Code sessions.  RET shows the session, g refreshes, a toggles this Emacs only / all."
  (setq tabulated-list-format [("State" 10 nil) ("Name" 18 nil) ("For" 5 nil) ("Bg" 3 nil) ("Last" 0 nil)]
        tabulated-list-padding 1
        tabulated-list-entries #'claude-dashboard--entries)
  (tabulated-list-init-header))
(define-key claude-dashboard-mode-map (kbd "RET") #'claude-dashboard-jump)
(define-key claude-dashboard-mode-map (kbd "a") #'claude-dashboard-toggle-all)

(defun claude-dashboard-toggle-all ()
  "Switch between this Emacs's sessions and all sessions."
  (interactive)
  (setq claude-dashboard-local-only (not claude-dashboard-local-only))
  (claude-dashboard-poke)
  (message "Claude dashboard: %s" (if claude-dashboard-local-only "this Emacs only" "all sessions")))

;;;###autoload
(defvar claude-dashboard-side 'left "Frame side for the dashboard pane.")
(defvar claude-dashboard-width 40 "Dashboard pane width in columns.")

(defun claude-dashboard ()
  "Toggle a side pane listing Claude Code sessions, the ones waiting on you first.
The pane stays put: RET shows a session in the main window, and
\[delete-other-windows] leaves it alone."
  (interactive)
  (let* ((b (get-buffer-create "*claude*"))
         (w (get-buffer-window b)))
    (if (and w (called-interactively-p 'any) (not (eq w (selected-window))))
        (delete-window w)
      (with-current-buffer b
        (unless (derived-mode-p 'claude-dashboard-mode) (claude-dashboard-mode))
        (tabulated-list-print t))
      (setq w (display-buffer-in-side-window
               b `((side . ,claude-dashboard-side) (slot . 0)
                   (window-width . ,claude-dashboard-width)
                   (preserve-size . (t . nil))
                   (window-parameters (no-delete-other-windows . t)
                                      (no-other-window . nil)))))
      (set-window-dedicated-p w t)
      (select-window w))))

(defun claude-dashboard-jump ()
  "Show the session at point: here if this Emacs has its buffer, else in its own Emacs via tmux."
  (interactive)
  (let* ((r (or (tabulated-list-get-id) (user-error "No session on this line")))
         (buf (concat "claude-" (alist-get 'name r)))
         (sock (alist-get 'emacs r)) (pane (alist-get 'tmux r)))
    (cond ((get-buffer buf)
           (when (window-parameter nil 'window-side) (select-window (get-mru-window nil nil t)))
           (switch-to-buffer buf))
          ((not (and sock pane)) (message "%s has no buffer here (cwd %s)" buf (alist-get 'cwd r)))
          ((not (file-exists-p (format "/run/user/%d/emacs/%s" (user-uid) sock)))
           (message "%s: its Emacs (%s) is gone; M-x claude-resume reopens it" buf sock))
          (t (call-process "emacsclient" nil 0 nil "-s" sock "-n" "-e" (format "(switch-to-buffer %S)" buf))
             (call-process "tmux" nil 0 nil "select-window" "-t" pane)))))

(defun claude-dashboard-poke ()
  "Refresh the mode-line count and the dashboard.  The status hook calls this via emacsclient."
  (let ((n (seq-count (lambda (r) (member (alist-get 'state r) '("needs-you" "idle")))
                      (claude--records))))
    (setq claude--mode-line (if (> n 0) (propertize (format " C:%d" n) 'face 'warning) "")))
  (force-mode-line-update t)
  (when-let* ((b (get-buffer "*claude*")))
    (with-current-buffer b (revert-buffer))))

;;;###autoload
(define-minor-mode claude-mode-line-mode
  "Show how many Claude sessions wait on you; refresh every minute (catches dead sessions)."
  :global t
  (when claude--timer (cancel-timer claude--timer) (setq claude--timer nil))
  (setq global-mode-string (delq 'claude--mode-line global-mode-string))
  (when claude-mode-line-mode
    (add-to-list 'global-mode-string 'claude--mode-line t)
    (setq claude--timer (run-with-timer 0 60 #'claude-dashboard-poke))))

(defun claude--start (name dir &rest args)
  "Run `claude -n NAME ARGS' in DIR in a new vterm buffer claude-NAME."
  (require 'vterm)
  (let ((buf (concat "claude-" name))
        (default-directory (file-name-as-directory (expand-file-name dir))))
    (when (get-buffer buf) (user-error "Buffer %s exists" buf))
    (with-current-buffer (vterm buf)
      (vterm-send-string (mapconcat #'shell-quote-argument
                                    `("env" ,(concat "CLAUDE_SESSION_NAME=" name)
                                      "claude" "-n" ,name ,@args) " "))
      (vterm-send-return))))

;;;###autoload
(defun claude-new (name dir &optional prompt)
  "Start a Claude session NAME in DIR, with an optional first PROMPT."
  (interactive (list (read-string "Session name: ")
                     (read-directory-name "Directory: " claude-default-directory)
                     (read-string "First prompt (empty for none): ")))
  (apply #'claude--start name dir (and prompt (not (string-empty-p prompt)) (list prompt))))

(defun claude--named-sessions ()
  "Alist (LABEL TITLE . JSONL) of named sessions; a transcript's last title wins."
  (let ((last (make-hash-table :test 'equal)) out)
    (dolist (l (process-lines-ignore-status
                "grep" "-r" "-o" "--include=*.jsonl" "\"customTitle\":\"[^\"]*\""
                (expand-file-name "~/.claude/projects")))
      (when (and (string-match "\\`\\(.*\\.jsonl\\):\"customTitle\":\"\\(.*\\)\"\\'" l)
                 (not (string-search "/subagents/" l)))
        (puthash (match-string 1 l) (match-string 2 l) last)))
    (maphash (lambda (f title)
               (push (cons (format "%s  [%s %s %s]" title
                                   (file-name-nondirectory (directory-file-name (file-name-directory f)))
                                   (format-time-string "%m-%d" (file-attribute-modification-time
                                                                (file-attributes f)))
                                   (substring (file-name-base f) 0 8))
                           (cons title f))
                     out))
             last)
    out))

;;;###autoload
(defun claude-resume (title file)
  "Reopen the named session TITLE (transcript FILE) in its own directory."
  (interactive (let* ((s (claude--named-sessions))
                      (hit (cdr (assoc (completing-read "Resume session: " s nil t) s))))
                 (list (car hit) (cdr hit))))
  (let ((cwd (with-temp-buffer
               (call-process "grep" nil t nil "-m1" "-o" "\"cwd\":\"[^\"]*\"" file)
               (goto-char (point-min))
               (and (re-search-forward "\"cwd\":\"\\([^\"]*\\)\"" nil t) (match-string 1)))))
    (claude--start title (or cwd default-directory) "--resume" (file-name-base file))))

(provide 'claude-dashboard)
