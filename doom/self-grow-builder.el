;;; self-grow-builder.el --- Review and apply personal shortcuts -*- lexical-binding: t; -*-

(require 'subr-x)

(defvar my/self-grow-bindings-file
  (expand-file-name "self-grow/bindings.tsv"
                    (or (bound-and-true-p doom-data-dir) user-emacs-directory))
  "Local history of approved shortcuts. Each line contains a key and a command.")

(defconst my/self-grow--shortcut-prefix "C-c j")
(defvar my/self-grow--shortcut-map nil)

(defun my/self-grow--binding-lines ()
  (when (file-exists-p my/self-grow-bindings-file)
    (with-temp-buffer
      (let ((coding-system-for-read 'utf-8-unix))
        (insert-file-contents my/self-grow-bindings-file))
      (let (lines)
        (goto-char (point-min))
        (while (< (point) (point-max))
          (unless (looking-at "\\([a-z0-9]\\)\t\\([^[:space:][:cntrl:]]+\\)\n")
            (user-error "%s の %d 行目を確認してください"
                        my/self-grow-bindings-file (line-number-at-pos)))
          (push (cons (match-string 1) (intern (match-string 2))) lines)
          (goto-char (match-end 0)))
        (nreverse lines)))))

(defun my/self-grow--verify-shortcut-prefix (&optional check-active)
  (let* ((keys (kbd my/self-grow--shortcut-prefix))
         (global (lookup-key (current-global-map) keys))
         (active (and check-active (key-binding keys))))
    (when (or (and global (not (eq global my/self-grow--shortcut-map)))
              (and active (not (eq active my/self-grow--shortcut-map))))
      (user-error "%s は別のキーマップで使用中です" my/self-grow--shortcut-prefix))))

(defun my/self-grow--install-shortcuts (lines)
  (when (or lines my/self-grow--shortcut-map)
    (my/self-grow--verify-shortcut-prefix)
    (let ((map (and lines (make-sparse-keymap))))
      (dolist (line lines)
        (define-key map (car line) (cdr line)))
      (define-key (current-global-map) (kbd my/self-grow--shortcut-prefix) map)
      (setq my/self-grow--shortcut-map map))))

(defun my/self-grow-builder-initialize ()
  "Install shortcuts previously approved on this machine."
  (condition-case err
      (my/self-grow--install-shortcuts (my/self-grow--binding-lines))
    (error (display-warning 'self-grow (error-message-string err)))))

(defun my/self-grow--write-bindings (old new)
  (let* ((dir (file-name-directory my/self-grow-bindings-file))
         (create-lockfiles t))
    (make-directory dir t)
    (when (stringp (file-locked-p my/self-grow-bindings-file))
      (user-error "別のEmacsがショートカットの更新中です"))
    (lock-file my/self-grow-bindings-file)
    (unwind-protect
        (progn
          (unless (equal old (my/self-grow--binding-lines))
            (user-error "確認中に履歴が更新されました。もう一度実行してください"))
          (my/self-grow--verify-shortcut-prefix t)
          (let ((tmp (make-temp-file (expand-file-name ".bindings-" dir))))
            (unwind-protect
                (progn
                  (let ((coding-system-for-write 'utf-8-unix))
                    (with-temp-file tmp
                      (dolist (line new)
                        (insert (car line) "\t" (symbol-name (cdr line)) "\n"))))
                  (rename-file tmp my/self-grow-bindings-file t))
              (when (file-exists-p tmp) (delete-file tmp))))
          (my/self-grow--install-shortcuts new))
      (unlock-file my/self-grow-bindings-file))))

(defun my/self-grow--review-binding (old new adding)
  ;; Each edit appends one record or removes the final record. That record is
  ;; the full file diff even when multiple keys have been assigned over time.
  (let* ((line (car (last (if adding new old))))
         (key (car line))
         (before (cdr (assoc key (reverse old))))
         (after (cdr (assoc key (reverse new))))
         (old-count (length old))
         (new-count (length new))
         (preview (get-buffer-create "*自己成長Emacs ショートカット差分*")))
    (when (save-window-excursion
            (pop-to-buffer preview)
            (let ((inhibit-read-only t))
              (erase-buffer)
              (insert (format "%s %s\n変更前  %s\n変更後  %s\n\n"
                              my/self-grow--shortcut-prefix key
                              (or before "未設定") (or after "未設定"))
                      (format "--- %s\n+++ %s\n"
                              my/self-grow-bindings-file my/self-grow-bindings-file)
                      (if adding
                          (format "@@ -%d,0 +%d @@\n+" old-count new-count)
                        (format "@@ -%d +%d,0 @@\n-" old-count new-count))
                      key "\t" (symbol-name (cdr line)) "\n")
              (special-mode)
              (goto-char (point-min)))
            (yes-or-no-p (if adding "この変更を適用しますか？ " "この変更を元に戻しますか？ ")))
      (my/self-grow--write-bindings old new)
      (message "%s %s → %s" my/self-grow--shortcut-prefix key (or after "未設定"))
      t)))

(defun my/self-grow-bind-command (&optional command)
  "Review and bind an interactive COMMAND under the personal shortcut prefix."
  (interactive)
  (my/self-grow--verify-shortcut-prefix t)
  (let* ((name (or command (read-command "登録するコマンド: ")))
         (old (my/self-grow--binding-lines)))
    (unless (and (symbolp name) (commandp name)
                 (not (string-match-p "[[:space:][:cntrl:]]" (symbol-name name))))
      (user-error "対話的コマンドを選んでください"))
    (let ((key (char-to-string
                (read-char-choice
                 (format "%s に続けて押すキー [a-z, 0-9]: " my/self-grow--shortcut-prefix)
                 (append (number-sequence ?a ?z) (number-sequence ?0 ?9))))))
      (when (eq name (cdr (assoc key (reverse old))))
        (user-error "このキーには既に %s が設定されています" name))
      (my/self-grow--review-binding old (append old (list (cons key name))) t))))

(defun my/self-grow-rollback ()
  "Review and undo the most recently approved shortcut change."
  (interactive)
  (let ((old (my/self-grow--binding-lines)))
    (unless old (user-error "元に戻す変更がありません"))
    (my/self-grow--review-binding old (butlast old) nil)))

(provide 'self-grow-builder)
;;; self-grow-builder.el ends here
