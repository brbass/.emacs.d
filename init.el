;;; -*- lexical-binding: t -*-
;;---------------------------;;
;; Avoid polluting this file ;;
;;---------------------------;;
(setq custom-file (locate-user-emacs-file "custom.el"))
(load custom-file 'noerror)

;;-----------------;;
;; Deferred tuning ;;
;;-----------------;;
;; Defer GC during minibuffer input
(add-hook 'minibuffer-setup-hook
          (lambda () (setq gc-cons-threshold most-positive-fixnum)))
(add-hook 'minibuffer-exit-hook
          (lambda () (setq gc-cons-threshold (* 32 1024 1024))))

;; Native compilation settings (if available)
(when (featurep 'native-compile)
  (setq native-comp-async-report-warnings-errors 'silent))

;; Print out how long Emacs took to load
(add-hook 'emacs-startup-hook
          (lambda ()
            (message "Emacs ready in %s (%d GCs)"
                     (emacs-init-time)
                     gcs-done)))

;;----------------------;;
;; General key bindings ;;
;;----------------------;;
;; No startup screen
(setq inhibit-startup-screen t)

;; Use spaces instead of tabs
(setq-default indent-tabs-mode nil)
(setq c-basic-offset 2)

;; Remove anything that could encourage mouse use and weakness
(when (fboundp 'menu-bar-mode)
  (menu-bar-mode -1)) ;; Removes the top menu bar
(when (fboundp 'tool-bar-mode)
  (tool-bar-mode -1)) ;; Removes the button toolbar
(when (fboundp 'scroll-bar-mode)
  (scroll-bar-mode -1)) ;; Removes the right scroll bar

;; Clean file complete
(setq minibuffer-auto-raise t)

;; Swap the actions of RET and C-j
(global-set-key (kbd "C-j") #'newline-and-indent)
(global-set-key (kbd "RET") #'newline)

;; Make it so C++ doesn't indent in namespace
(defun my/c++-namespace-indent-fix ()
  "Don't indent code inside C++ namespace blocks."
  (c-set-offset 'innamespace 0))
(add-hook 'c++-mode-hook 'my/c++-namespace-indent-fix)

;; Show the column number and containing function
(column-number-mode 1)
(which-function-mode 1)

;; Reload file quickly
(defun my/revert-buffer ()
  "Revert buffer from disk. Ask for confirmation only if buffer has unsaved changes."
  (interactive)
  (if (buffer-modified-p)
      (when (yes-or-no-p "Buffer has unsaved changes. Revert anyway? ")
        (revert-buffer :ignore-auto :noconfirm))
    (revert-buffer :ignore-auto :noconfirm)))
(global-set-key (kbd "C-c r") 'my/revert-buffer)

;; Make sure we only have one thread in eshell
(add-hook 'eshell-mode-hook
          (lambda ()
            (setenv "OMP_NUM_THREADS" "1")))

;; Automatically follow symlinks to git-controlled files without prompting
(setq vc-follow-symlinks t)

;; Avoid automatic splitting of windows vertically
(setq split-height-threshold nil)

;; Ediff otherwise splits vertically
(setq ediff-split-window-function 'split-window-horizontally)

;; Use minibuffers in minibuffers!
;; (setf enable-recursive-minibuffers t)

;; Set faces that win over the theme. Emacs 31's use-package :custom-face
;; only changes a face's default spec, which themes override, so use this
;; instead (it is what :custom-face did through Emacs 30).
(defun my/override-faces (specs)
  "Apply each (FACE SPEC) in SPECS as an override above any theme."
  (dolist (s specs)
    (face-spec-set (car s) (cadr s))))

;; Use ibuffer for C-x C-b
(use-package ibuffer
  :ensure nil
  :defer t
  :bind ("C-x C-b" . ibuffer)
  :config
  (setq ibuffer-expert t)
  (define-key ibuffer-mode-map (kbd "M-o") nil)
  (my/override-faces
   '((ibuffer-filter-group-name-face ((t (:inherit font-lock-keyword-face :bold t)))))))
(use-package ibuffer-project
  :after ibuffer
  :hook
  (ibuffer . (lambda ()
               (setq ibuffer-filter-groups (ibuffer-project-generate-filter-groups))
               (unless (eq ibuffer-sorting-mode 'project-file-relative)
                 (ibuffer-do-sort-by-project-file-relative)))))

;;-----------------------------;;
;; Run commands in minibuffers ;;
;;-----------------------------;;
(defun my/get-key (key)
  "Return the nearest preceding value of KEY in a Markdown buffer.
KEY should be a string like \"dir:\" or \"path:\".
Only searches Markdown buffers and returns only a valid directory if applicable."
  (when (derived-mode-p 'markdown-mode 'gfm-mode)
    (save-excursion
      ;; Search for the key
      (when (re-search-backward (format "^%s:[[:space:]]*\\(.*\\)$" (regexp-quote key)) nil t)
        (let ((val (string-trim (match-string 1))))
          ;; For keys representing directories, validate they exist
          (if (member key '("dir" "path"))
              (when (file-directory-p val)
                (file-name-as-directory val))
            val))))))
(defvar my/async-edit nil
  "When non-nil, `my/with-data-keys' prompts to view/edit dir and path
before running.  Bound to the prefix arg by the async send commands, so
`C-u M-&' / `C-u M-*' / `C-u M-|' let you confirm or change them.")
(defmacro my/with-data-keys (&rest body)
  "Execute BODY in dir: and path: from Markdown buffer if present.
Loads direnv for the target directory and ensures the resulting
environment is inherited by subprocesses (e.g. async-shell-command).
When `my/async-edit' is non-nil, prompt to view/edit dir and path first
(prefilled with the detected values, editable)."
  `(let ((orig-dir default-directory)
         (dir (my/get-key "dir"))
         (new-path (my/get-key "path"))
         (old-path (getenv "PATH"))
         (orig-env (copy-sequence process-environment)))
     ;; Optionally let the user see and tweak dir/path before running.
     (when my/async-edit
       (setq dir (file-name-as-directory
                  (read-directory-name "dir: " (or dir default-directory) nil t)))
       (let ((p (string-trim
                 (read-string "path (prepended to PATH, blank for none): "
                              (or new-path "")))))
         (setq new-path (unless (string-empty-p p) p))))
     (unwind-protect
         (progn
           ;; Load direnv for the target directory
           (when dir
             (setq default-directory dir)
             (when (fboundp 'direnv-update-environment)
               (direnv-update-environment dir)))
           (when new-path (setenv "PATH" (concat new-path ":" (getenv "PATH"))))
           ;; Let-bind process-environment so async subprocesses inherit it
           (let ((process-environment (copy-sequence process-environment))
                 (default-directory default-directory))
             ,@body))
       ;; Restore the original environment
       (setq process-environment orig-env)
       (setq default-directory orig-dir))))
(defun my/async-shell-insert-command-header (buf command)
  "Insert COMMAND as a header at the top of BUF."
  (with-current-buffer buf
    (let ((inhibit-read-only t))
      (goto-char (point-min))
      (insert (format "$ %s\n\n" command)))))
(defun my/async-shell-buffer-name (command)
  "Return a buffer name based on COMMAND, stripping leading spaces."
  (let ((trimmed (string-trim-left command)))
    trimmed))
(defun my/strip-backticks (str)
  "Remove leading/trailing backticks and whitespace from STR."
  (string-trim (replace-regexp-in-string "`" "" str)))
(defun my/async-send-current-line (&optional edit)
  "Send the current line to an async shell command, running in dir: if present.
With a prefix arg (EDIT), view/edit dir and path before running."
  (interactive "P")
  (let ((my/async-edit edit)
        (line (my/strip-backticks (thing-at-point 'line t))))
    (my/with-data-keys
     (let ((buf (my/async-shell-buffer-name line)))
       (async-shell-command line buf)))))
(defun my/async-send-current-region (start end &optional edit)
  "Send the current region to an async shell command, running in dir: if present.
With a prefix arg (EDIT), view/edit dir and path before running."
  (interactive "r\nP")
  (let ((my/async-edit edit)
        (region-text (my/strip-backticks (buffer-substring-no-properties start end))))
    (my/with-data-keys
     (let ((buf (my/async-shell-buffer-name region-text)))
       (async-shell-command region-text buf)))))
(defun my/async-shell-command (command &optional edit)
  "Run COMMAND asynchronously, using a buffer named after the command, in dir: if present.
With a prefix arg (EDIT), view/edit dir and path before running."
  (interactive
   (list (read-shell-command "Async shell command: "
                             nil 'shell-command-history)
         current-prefix-arg))
  (let ((my/async-edit edit)
        (command (my/strip-backticks command)))
    (my/with-data-keys
     (let ((buf (my/async-shell-buffer-name command)))
       (async-shell-command command buf)))))
;; (defun my/async-shell-rerun ()
;;   "Rerun the async shell command (buffer name) in current directory."
;;   (interactive)
;;   (let ((command (buffer-name)))
;;     (async-shell-command command (current-buffer))))

;; Bind them!
(global-set-key (kbd "M-*") 'my/async-send-current-region)
(global-set-key (kbd "M-|") 'my/async-send-current-line)
(global-set-key (kbd "M-&") 'my/async-shell-command)
;; (with-eval-after-load 'simple
;;   (define-key shell-command-mode-map (kbd "M-_") #'my/async-shell-rerun))

;; Use zsh for shell commands (M-!, M-&, async-shell-command)
(setq shell-file-name "zsh")
(setq shell-command-switch "-ic")

;; To auto-hide the body in outline mode, add this line
;;   ((markdown-mode . ((eval . (outline-hide-body)))))
;; to the .dir-locals.el in the directory with a file
(setq safe-local-variable-values '((eval outline-hide-body)))

;;-----------------;;
;; Set up packages ;;
;;-----------------;;

(require 'package)
(add-to-list 'package-archives '("melpa" . "https://melpa.org/packages/") t)
(add-to-list 'package-archives '("gnu" . "https://elpa.gnu.org/packages/") t)

;; Bootstrap use-package
(unless (package-installed-p 'use-package)
  (package-refresh-contents)
  (package-install 'use-package))
(require 'use-package)
(setq use-package-always-ensure t)

;; Undo/redo window layout changes (handy after a split):
;;   C-c <left>  restore previous layout   C-c <right>  redo
(winner-mode 1)

;; Ace window for switching windows easily
(use-package ace-window
  :defer t
  :bind (("M-o" . ace-window))
  :init
  (with-eval-after-load 'term
    (define-key term-raw-map (kbd "M-o") 'ace-window))
  :config
  (setq aw-scope 'frame))

;; Recursive tree comparison
(use-package ztree
  :defer t
  :commands (ztree-diff ztree-dir))

;; For using git in emacs
(use-package magit
  :defer t
  :commands (magit-status magit-dispatch magit-file-dispatch))

;; One server per Emacs instance, since several run at once (one per tmux
;; window); each vterm points emacsclient at its own Emacs below
(use-package server
  :ensure nil
  :config
  (setq server-name (format "server-%d" (emacs-pid)))
  (unless (server-running-p server-name)
    (server-start)))

;; Performant terminal emulator
(use-package vterm
  :defer t
  :commands vterm
  :bind (:map vterm-mode-map
         ("C-c C-j" . vterm-copy-mode)
         :map vterm-copy-mode-map
         ("C-c C-k" . vterm-copy-mode))
  :init
  (setq vterm-keymap-exceptions
        '("C-c" "C-x" "C-u" "C-g" "C-h" "C-l" "M-x" "M-o" "C-y" "M-y"))
  :config
  ;; zshrc sets EDITOR to emacsclient when this is present
  (add-to-list 'vterm-environment (concat "EMACS_SOCKET_NAME=" server-name))
  (defun my/vterm-send-escape ()
    "Send ESC to the terminal."
    (interactive)
    (vterm-send-string "\e"))
  (define-key vterm-mode-map (kbd "M-e") #'my/vterm-send-escape))

;; Claude Code sessions: dashboard, mode-line count, start/resume
(use-package claude-dashboard
  :ensure nil
  :load-path "lisp"
  :commands (claude-dashboard claude-new claude-resume claude-dashboard-poke claude-mode-line-mode)
  :bind (("C-c c d" . claude-dashboard) ("C-c c n" . claude-new) ("C-c c r" . claude-resume))
  :hook (emacs-startup . claude-mode-line-mode))

;; For automatically loading direnv
(use-package direnv
  :config
  (direnv-mode))
;; Otherwise opens warning buffer if direnv fails (deferred: the variable is
;; void until warnings.el loads)
(with-eval-after-load 'warnings
  (add-to-list 'warning-suppress-types '(direnv)))

;; Better color theme
;; (use-package gruvbox-theme
;;   :config
;;   (load-theme 'gruvbox-dark-hard t))
(use-package nordic-night-theme
  :config
  (load-theme 'nordic-night t))

;; Show available keybindings after prefix
(use-package which-key
  :config
  (which-key-mode))

;; Vertico - incremental completion
(use-package vertico
  :init
  (vertico-mode 1)
  :config
  (setq vertico-count 30
        vertico-resize nil
        vertico-cycle nil)
  ;; (vertico-buffer-mode 1)
  ;; (setq vertico-buffer-display-action
  ;;       '(display-buffer-in-side-window
  ;;         (side . left)
  ;;         (window-width . 0.3)))
  :bind (:map vertico-map
         ("TAB" . minibuffer-complete)))

;; Marginalia - annotations in completion
(use-package marginalia
  :init
  (marginalia-mode))

;; Orderless - flexible matching
(use-package orderless
  :custom
  (completion-category-defaults nil)
  (completion-category-overrides '((file (styles orderless partial-completion))))
  (completion-styles '(orderless basic))
  :config
  (setq orderless-smart-case t)
  (setq orderless-matching-styles
        '(orderless-literal      ; exact substring (like substring)
          orderless-prefixes)))  ; initials at delimiters (like partial-completion)

;; ;; Prescient - frecency sorting (best matches rise to top)
;; (use-package prescient
;;   :defer t)

;; (use-package vertico-prescient
;;   :after (vertico orderless prescient)
;;   :config
;;   (setq vertico-prescient-enable-filtering nil)  ; use orderless for filtering, prescient for sorting
;;   (vertico-prescient-mode 1))

;; Acting on selected files
(use-package embark
  :defer t
  :bind (("C-c ." . embark-act)
         ("C-c ;" . embark-export)))

(use-package embark-consult
  :after embark)

;; Consult for better search commands
(use-package consult
  :defer t
  :bind (("C-c g" . consult-ripgrep)
         ("C-c s" . consult-git-grep)
         ("C-c l" . consult-line))
  :config
  (setq consult-ripgrep-args
        "rg --null --line-buffered --color=never --max-columns=1000 --path-separator / --smart-case --no-heading --with-filename --line-number --search-zip")
  (setq consult-git-grep-args
        "git --no-pager grep --null --color=never --full-name --line-number -i"))

(use-package consult-ls-git
  :defer t
  :bind (("C-c f" . consult-ls-git-ls-files)))

;; Quick project directory switching from any minibuffer (C-c d)
(use-package consult-dir
  :defer t
  :bind (("C-c d" . consult-dir)
         :map vertico-map
         ("C-c d" . consult-dir))
  :config
  (setq consult-dir-default-command #'consult-dir-dired)
  ;; Same directory ranking as `z' in the shell
  (defvar my/consult-dir--source-zoxide
    `(:name "Zoxide" :narrow ?z :category file :face consult-file
      :history file-name-history
      :enabled ,(lambda () (executable-find "zoxide"))
      :items ,(lambda ()
                (mapcar #'file-name-as-directory
                        (process-lines "zoxide" "query" "--list")))))
  (setq consult-dir-sources
        '(my/consult-dir--source-zoxide
          consult-dir--source-recentf
          consult-dir--source-project
          consult-dir--source-bookmark)))

;; Markdown support
(use-package markdown-mode
  :defer t
  :mode (("\\.md\\'" . markdown-mode)
         ("\\.markdown\\'" . markdown-mode))
  :config
  (setq markdown-fontify-code-blocks-natively t
        markdown-enable-math t
        markdown-header-scaling t)
  ;; Override theme's hardcoded inline-code color
  ;; Using font-lock-warning-face (orange/nord12). Alternatives:
  ;;   font-lock-constant-face (blue/nord09)
  ;;   font-lock-string-face (green/nord14)
  ;;   warning (yellow/nord13)
  ;;   font-lock-keyword-face (purple/nord15)
  (set-face-attribute 'markdown-inline-code-face nil
                      :foreground (face-foreground 'font-lock-keyword-face))
  (set-face-attribute 'markdown-code-face nil
                      :foreground (face-foreground 'font-lock-keyword-face))
  (my/override-faces
   '((markdown-header-face-1 ((t (:inherit font-lock-constant-face :weight bold :underline t))))
     (markdown-header-face-2 ((t (:inherit font-lock-type-face :weight bold))))
     (markdown-header-face-3 ((t (:inherit font-lock-function-name-face :weight bold))))
     (markdown-header-face-4 ((t (:inherit font-lock-preprocessor-face :weight bold))))
     (markdown-header-face-5 ((t (:inherit font-lock-variable-name-face :slant italic))))
     (markdown-header-face-6 ((t (:inherit font-lock-comment-face :slant italic))))
     (markdown-comment-face ((t (:inherit font-lock-comment-face :slant italic))))
     (markdown-italic-face ((t (:inherit font-lock-builtin-face :slant italic)))))))

;; Language server support
(use-package lsp-mode
  :defer t
  :commands (lsp lsp-deferred)
  :bind (("M-'" . lsp-find-references))
  :config
  (setq lsp-diagnostics-provider :flycheck
        ;; corfu shows completions via capf; there is no company or yasnippet
        lsp-completion-provider :none
        lsp-enable-snippet nil
        lsp-session-file nil
        lsp-log-io nil
        lsp-enable-on-type-formatting nil
        lsp-enable-indentation nil)
  ;; Uncomment to enable LSP automatically in specific modes:
  ;; :hook ((python-mode . lsp-deferred)
  ;;        (c++-mode . lsp-deferred)
  ;;        (c-mode . lsp-deferred)
  ;;        (fortran-mode . lsp-deferred)
  ;;        (f90-mode . lsp-deferred)
  ;;        (sh-mode . lsp-deferred)
  ;;        (rust-mode . lsp-deferred))
  )

(use-package lsp-pyright
  :after lsp-mode)

(use-package lsp-treemacs
  :after lsp-mode)

(use-package lsp-ui
  :after lsp-mode)

(use-package flycheck
  :after lsp-mode)

;; In-buffer completion popup (loads with LSP)
(use-package corfu
  :after lsp-mode
  :init
  (global-corfu-mode)
  :config
  (setq corfu-auto t
        corfu-auto-delay 0.2
        corfu-auto-prefix 2))
;; Emacs 31 shows corfu popups in terminals natively
(use-package corfu-terminal
  :if (< emacs-major-version 31)
  :after corfu
  :init
  (corfu-terminal-mode))

;; LLM support
(use-package agent-shell
  :defer t)

;;-----------------------;;
;; Check for local files ;;
;;-----------------------;;

;; (defun my/host-arch ()
;;   "Return a simple host descriptor like ubuntu24_04."
;;   (let* ((os (string-trim (shell-command-to-string "lsb_release -is | tr '[:upper:]' '[:lower:]'")))
;;          (ver (string-trim (shell-command-to-string "lsb_release -rs | tr '.' '_'"))))
;;     (format "%s%s" os ver)))

;; ;; Load machine-specific init file if it exists
;; (let ((host-init-file (expand-file-name
;;                        (format "init.%s.el" (my/host-arch))
;;                        user-emacs-directory)))
;;   (when (file-exists-p host-init-file)
;;     (load-file host-init-file)))
