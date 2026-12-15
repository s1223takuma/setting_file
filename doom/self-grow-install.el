;;; self-grow-install.el --- Install reviewed feature recipes -*- lexical-binding: t; -*-

(require 'subr-x)
(require 'lisp-mode)
(require 'dnd)

(defvar doom-user-dir)
(defvar doom-emacs-dir)
(defvar doom-local-dir)
(defconst my/self-grow-install--recipes
  '(("feature:org-transclusion"
     :package org-transclusion :repo "nobiot/org-transclusion"
     :pin "e6e638710e90198070c9b07ebdaa345a79f74706" :command org-transclusion-add)
    ("feature:org-download"
     :package org-download :repo "abo-abo/org-download"
     :pin "c8be2611786d1d8d666b7b4f73582de1093f25ac" :command org-download-image)))
(defun my/self-grow-install--declaration (recipe)
  (format "(package! %s :recipe (:host github :repo %S) :pin %S)"
          (plist-get recipe :package) (plist-get recipe :repo) (plist-get recipe :pin)))
(defconst my/self-grow-install--log "*育成ノート Doom sync*")
(defvar my/self-grow-install--process nil)

(defun my/self-grow-install-available-p (id)
  "Return non-nil if ID has a reviewed installation recipe."
  (and (assoc id my/self-grow-install--recipes) t))

(defun my/self-grow-install--snapshot (file recipe)
  "Return FILE's content hash and the literal suffix required by the recipe."
  (when-let ((buffer (find-buffer-visiting file)))
    (when (buffer-modified-p buffer)
      (user-error "packages.el に未保存の編集があります。保存してから開き直してください")))
  (with-temp-buffer
    (insert-file-contents file)
    (set-syntax-table emacs-lisp-mode-syntax-table)
    (check-parens)
    (goto-char (point-min))
    (let ((hash (secure-hash 'sha256 (current-buffer)))
          (declaration (my/self-grow-install--declaration recipe))
          (package (plist-get recipe :package))
          found)
      (while (re-search-forward (format "([[:space:]\n]*package![[:space:]\n]+%s\\_>"
                                        (regexp-quote (symbol-name package))) nil t)
        (let ((start (match-beginning 0)))
          (unless (nth 8 (save-excursion (syntax-ppss start)))
            (unless (and (not found)
                         (zerop (car (save-excursion (syntax-ppss start))))
                         (save-excursion
                           (goto-char start)
                           (looking-at-p (regexp-quote declaration))))
              (user-error "%s の既存宣言を確認してください。場所と内容が今回のレシピと異なります" package))
            (setq found t))))
      (cons hash
            (unless found
              (goto-char (point-max))
              (concat (unless (bolp) "\n") declaration "\n"))))))

(defun my/self-grow-install--confirm (file addition recipe)
  (save-window-excursion
    (pop-to-buffer (get-buffer-create "*育成ノート 導入差分*"))
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert (format "%s  %s\n\n%s\n" (plist-get recipe :package) (plist-get recipe :pin) file)
              (if addition
                  (concat "末尾に以下を追加します。\n\n" addition)
                "このバージョンの宣言は保存済みです。\n")
              "\nDoomの構成全体を doom sync -U で同期し、導入したバージョンを確認します。\n")
      (special-mode)
      (goto-char (point-min)))
    (yes-or-no-p "この内容で doom sync -U を実行しますか？ ")))

(defun my/self-grow-install--append (file snapshot recipe)
  ;; Recheck the preview under the visiting-file lock. Appending preserves
  ;; other bytes, permissions, and symlinks on disk.
  (let ((create-lockfiles t))
    (when (stringp (file-locked-p file))
      (user-error "別のEmacsが packages.el を編集中です"))
    (lock-file file)
    (unwind-protect
        (progn
          (unless (equal snapshot (my/self-grow-install--snapshot file recipe))
            (user-error "確認中に packages.el が変わりました。差分を開き直してください"))
          (when (cdr snapshot)
            (let ((coding-system-for-write 'utf-8-unix))
              (write-region (cdr snapshot) nil file t 'silent))
            (when-let ((buf (find-buffer-visiting file)))
              (with-current-buffer buf
                (unless (buffer-modified-p) (revert-buffer t t t))))))
      (unlock-file file))))

(defun my/self-grow-install--verify (recipe)
  "Verify the checked-out revision and load the installed build."
  (let* ((package (plist-get recipe :package))
         (command (plist-get recipe :command))
         (straight-dir (expand-file-name "straight/" doom-local-dir))
         (repo (expand-file-name (format "repos/%s/" package) straight-dir))
         (build (expand-file-name (format "build-%s/%s/" emacs-version package) straight-dir))
         (source (expand-file-name (format "%s.el" package) build)))
    (unless (and (file-readable-p source)
                 (with-temp-buffer
                   (and (eq 0 (process-file "git" nil t nil "-C" repo "rev-parse" "HEAD"))
                        (equal (plist-get recipe :pin) (string-trim (buffer-string))))))
      (user-error "ビルド済みライブラリと指定したコミットを確認できませんでした"))
    (let ((load-path (cons build load-path))
          ;; org-download enables its drop handler when loaded. The Org hook
          ;; enables it in the notes that use it.
          (dnd-protocol-alist dnd-protocol-alist))
      (require package)
      (let ((definition (symbol-file command 'defun)))
        (unless (and (commandp command) definition
                     (or (file-in-directory-p definition repo)
                         (file-in-directory-p definition build)))
          (user-error "実行中の %s の読み込み元を確認できませんでした" command))))
    (add-to-list 'load-path build)))

(defun my/self-grow-install--start-sync (file executable recipe on-success)
  (let ((buf (get-buffer-create my/self-grow-install--log))
        (default-directory doom-emacs-dir)
        (process-environment (copy-sequence process-environment)))
    (setenv "DOOMDIR" doom-user-dir)
    (setenv "EMACSDIR" doom-emacs-dir)
    (setenv "DOOMLOCALDIR" doom-local-dir)
    (setenv "EMACS" (shell-quote-argument (expand-file-name invocation-name invocation-directory)))
    (setenv "PATH" (string-join (delq nil (copy-sequence exec-path)) path-separator))
    (with-current-buffer buf
      (let ((inhibit-read-only t)) (erase-buffer))
      (setq default-directory doom-emacs-dir))
    (setq my/self-grow-install--process
          (make-process
           :name "self-grow-doom-sync" :buffer buf :command (list executable "sync" "-U")
           :connection-type 'pipe :noquery nil
           :sentinel
           (lambda (p _event)
             (when (memq (process-status p) '(exit signal))
               (when (eq p my/self-grow-install--process)
                 (setq my/self-grow-install--process nil))
               (condition-case err
                   (progn
                     (unless (and (eq (process-status p) 'exit) (zerop (process-exit-status p)))
                       (error "doom sync が終了コード %s で停止しました" (process-exit-status p)))
                     (when (cdr (my/self-grow-install--snapshot file recipe))
                       (error "同期中に packages.el の対象宣言が変わりました"))
                     (let ((default-directory doom-emacs-dir))
                       (my/self-grow-install--verify recipe))
                     (funcall on-success)
                     (message "%s を導入しました。M-x %s を使えます"
                              (plist-get recipe :package) (plist-get recipe :command)))
                 (error
                  (display-warning
                   'self-grow
                   (format (concat "%s。ログは %s。設定を確認して導入ボタンで再試行できます。"
                                   "取り消す場合は %s の %s の宣言を確認し、"
                                   "今回追加した1行だけを削除して doom sync -U を実行してください。")
                           (error-message-string err) my/self-grow-install--log file
                           (plist-get recipe :package)))))))))
    ;; This noninteractive invocation must finish or fail if a tool prompts.
    (when (process-live-p my/self-grow-install--process)
      (process-send-eof my/self-grow-install--process))
    (display-buffer buf)
    my/self-grow-install--process))

(defun my/self-grow-install (idea on-success)
  "Preview the reviewed recipe for IDEA and notify ON-SUCCESS after verification."
  (when (process-live-p my/self-grow-install--process)
    (user-error "育成ノートで doom sync を実行中です"))
  (let* ((recipe (or (cdr (assoc (plist-get idea :id) my/self-grow-install--recipes))
                     (user-error "この提案には確認済みの導入レシピがありません")))
         (file (file-truename (expand-file-name "packages.el" doom-user-dir)))
         (executable (expand-file-name "bin/doom" doom-emacs-dir))
         (snapshot (my/self-grow-install--snapshot file recipe)))
    (unless (file-executable-p executable) (user-error "bin/doom を実行できません"))
    (when (my/self-grow-install--confirm file (cdr snapshot) recipe)
      (my/self-grow-install--append file snapshot recipe)
      (condition-case err
          (my/self-grow-install--start-sync file executable recipe on-success)
        (file-error
         (user-error "宣言は保存済みです。doom sync を開始できませんでした: %s"
                     (error-message-string err)))))))

(provide 'self-grow-install)
;;; self-grow-install.el ends here
