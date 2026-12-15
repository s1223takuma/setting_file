;;; self-grow.el --- Improve Doom Emacs together -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'button)
(require 'sqlite)
(require 'self-grow-observer)
(require 'self-grow-advisor)
(require 'self-grow-builder)
(require 'self-grow-install)
(declare-function gptel-request "gptel-request")
(declare-function evil-define-key* "evil-core")
(declare-function org-noter "org-noter" (&optional arg))
(declare-function org-download-enable "org-download" ())

(defvar my/self-grow-journal-file
  (expand-file-name "self-grow/journal.sqlite"
                    (if (boundp 'doom-data-dir) doom-data-dir user-emacs-directory)))
(defvar my/self-grow--connection nil)
(defvar my/self-grow--timer nil)
(defvar my/self-grow--request nil)
(defvar my/self-grow--asking nil)
(defvar-local my/self-grow--context nil)
(defconst my/self-grow--buffer "*Emacs 育成ノート*")
(defvar my/self-grow-interests
  '("Orgで講義と研究のノート" "PDF・LaTeX" "Pythonの実験とグラフ" "Blenderや外部アプリとの連携")
  "Workflows to prefer when choosing new ideas for this Emacs.")

(defun my/self-grow--archive-old-pending (db)
  "Move an unreviewed shortcut suggestion into the journal's history."
  (sqlite-execute db "UPDATE proposals SET status='archived'
                      WHERE status='pending' AND id LIKE 'shortcut:%'"))

(defun my/self-grow--db ()
  "Open the journal only when needed."
  (or my/self-grow--connection
      (progn
        (unless (sqlite-available-p) (user-error "育成ノートには SQLite 対応の Emacs が必要です"))
        (let ((dir (file-name-directory my/self-grow-journal-file)))
          (unless (file-directory-p dir)
            (make-directory dir t)
            (set-file-modes dir #o700)))
        (let ((db (sqlite-open my/self-grow-journal-file)))
          (unwind-protect
              (progn
                (set-file-modes my/self-grow-journal-file #o600)
                (sqlite-execute db "PRAGMA busy_timeout=1000")
                (sqlite-execute db "CREATE TABLE IF NOT EXISTS proposals
                  (id TEXT PRIMARY KEY, title TEXT, reason TEXT, action TEXT, command TEXT, mode TEXT,
                   source TEXT, status TEXT DEFAULT 'pending', feedback TEXT DEFAULT '',
                   created INTEGER NOT NULL)")
                (sqlite-execute db "CREATE UNIQUE INDEX IF NOT EXISTS one_pending ON proposals(status)
                                    WHERE status='pending'")
                (sqlite-execute db "CREATE TABLE IF NOT EXISTS chats
                                    (id INTEGER PRIMARY KEY, question TEXT, answer TEXT)")
                (sqlite-execute db "CREATE TABLE IF NOT EXISTS preferences
                                    (name TEXT PRIMARY KEY, enabled INTEGER NOT NULL)")
                (my/self-grow--archive-old-pending db)
                (setq my/self-grow--connection db))
            (unless my/self-grow--connection (sqlite-close db)))))))

(defun my/self-grow--proposals ()
  (mapcar
   (pcase-lambda (`(,id ,title ,reason ,action ,command ,mode ,source ,status ,feedback ,created))
     (list :id id :title title :reason reason :action action :command (intern-soft command)
           :mode (intern-soft mode) :source (intern source) :status (intern status)
           :feedback feedback :created created))
   (sqlite-select (my/self-grow--db)
                  "SELECT id,title,reason,action,command,mode,source,status,feedback,created
                   FROM proposals ORDER BY created DESC,rowid DESC")))

(defun my/self-grow--remember (p)
  (let ((db (my/self-grow--db)))
    (sqlite-execute
     db "INSERT OR IGNORE INTO proposals(id,title,reason,action,command,mode,source,created)
         VALUES(?,?,?,?,?,?,?,?)"
     (vector (plist-get p :id) (plist-get p :title) (plist-get p :reason) (plist-get p :action)
             (symbol-name (plist-get p :command)) (symbol-name (plist-get p :mode))
             (symbol-name (plist-get p :source)) (floor (float-time))))
    (= 1 (caar (sqlite-select db "SELECT changes()")))))

(defun my/self-grow--refresh ()
  (when-let ((buf (get-buffer my/self-grow--buffer)))
    (with-current-buffer buf (my/self-grow--render))))

(defun my/self-grow--decide (proposal status)
  (let ((feedback (read-string "理由・好み（空欄可）: ")))
    (sqlite-execute (my/self-grow--db)
                    "UPDATE proposals SET status=?,feedback=? WHERE id=? AND status='pending'"
                    (vector (symbol-name status) feedback (plist-get proposal :id))))
  (my/self-grow--refresh))

(defun my/self-grow--clear-observations ()
  (call-interactively #'self-grow-observer-clear)
  (my/self-grow--refresh))

(defun my/self-grow--suggest (&optional ai quiet)
  (if my/self-grow--request
      (unless quiet (message "改善提案を待っています"))
    (let* ((entries (my/self-grow--proposals))
           (pending (seq-find (lambda (p) (eq (plist-get p :status) 'pending)) entries))
           (latest-idea (seq-find (lambda (p) (string-prefix-p "feature:" (plist-get p :id)))
                                  entries)))
      (cond
       (pending (unless quiet (message "育成ノートに未確認の提案があります")))
       ((and quiet latest-idea (< (- (float-time) (plist-get latest-idea :created)) 86400)) nil)
       (t
        (let ((observations (self-grow-observer-top 24)))
          (setq my/self-grow--request t)
          (condition-case err
              (my/self-grow-suggest
               observations entries
               (lambda (proposal)
                 (setq my/self-grow--request nil)
                 (cond
                  ((and proposal (my/self-grow--remember proposal))
                   (message "Emacs 育成ノートに提案があります: %s  (SPC o G)" (plist-get proposal :title)))
                  ((not quiet)
                   (message "候補集に未確認の新しい案はありません")))
                 (my/self-grow--refresh))
               ai (or my/self-grow--context (my/self-grow--inspect)))
            (error (setq my/self-grow--request nil)
                   (signal (car err) (cdr err))))))))))

(defun my/self-grow--auto-ai-p ()
  (equal 1 (caar (sqlite-select (my/self-grow--db)
                                "SELECT enabled FROM preferences WHERE name='auto-ai'"))))

(defun my/self-grow--toggle-auto-ai ()
  (sqlite-execute (my/self-grow--db)
                  "INSERT INTO preferences VALUES('auto-ai',1)
                   ON CONFLICT(name) DO UPDATE SET enabled=1-enabled")
  (my/self-grow--refresh))

(defun my/self-grow--on-idle ()
  (when (and (file-exists-p my/self-grow-journal-file) (not (active-minibuffer-window)))
    (condition-case err (my/self-grow--suggest (my/self-grow--auto-ai-p) t)
      (error (message "育成ノート: %s" (error-message-string err))))))

(defun my/self-grow--inspect ()
  "Describe the environment without reading editing contents."
  (let ((commands '(my/project-home-open my/notebook-open my/notebook-console my/herdr-calendar
                    my/open-web-in-emacs my/markdown-pdf-build org-agenda magit-status)))
    (list :emacs emacs-version :mode major-mode :interests my/self-grow-interests
          :minor-modes (seq-filter (lambda (mode) (and (boundp mode) (symbol-value mode)))
                                   '(evil-local-mode flycheck-mode eglot-managed-mode lsp-mode
                                     gptel-mode code-cells-mode my/notebook-mode org-indent-mode))
          :commands (mapcar (lambda (command)
                              (let ((key (where-is-internal command nil t)))
                                (list :command command :key (and key (key-description key)))))
                            (seq-filter #'commandp commands)))))

(defvar gptel-use-context)
(defvar gptel-use-tools)
(defvar gptel-context)
(defvar gptel-tools)

(defun my/self-grow--ask ()
  (when my/self-grow--asking (user-error "回答を待っています"))
  (unless (require 'gptel nil t) (user-error "gptel が読み込めません"))
  (let* ((question (string-trim (read-string "Emacsについて相談（質問と回答は育成ノートに保存）: ")))
         (db (my/self-grow--db))
         (decisions (seq-take (my/self-grow--proposals) 8))
         (history (reverse (sqlite-select db "SELECT substr(question,1,600),substr(answer,1,1000)
                                              FROM chats ORDER BY id DESC LIMIT 3")))
         (context (or my/self-grow--context (my/self-grow--inspect)))
         (prompt (format "環境: %S\n最近の操作: %S\n過去の提案と判断: %S\n最近の相談: %S\n今回の相談: %s"
                         context (self-grow-observer-top 10)
                         (mapcar (lambda (p) (list (plist-get p :title) (plist-get p :status)
                                              (truncate-string-to-width (plist-get p :feedback) 240))) decisions)
                         history question))
         (gptel-use-context nil) (gptel-use-tools nil) (gptel-context nil) (gptel-tools nil))
    (when (string-empty-p question) (user-error "相談内容を入力してください"))
    (setq my/self-grow--asking t)
    (condition-case err
        (gptel-request
         prompt :stream nil :transforms nil
         :system (concat "あなたはこのEmacsを利用者と育てる相談相手です。環境情報と本人の好みをもとに日本語で簡潔に答えてください。"
                         "コマンド名は org-agenda のような名前です。環境情報の :command と :key をそのまま使い、"
                         "わからないキーバインドは作らないでください。未観測のことは推測と示してください。")
         :callback (lambda (response info)
                     (cond
                      ((stringp response)
                       (setq my/self-grow--asking nil)
                       (sqlite-execute db "INSERT INTO chats(question,answer) VALUES(?,?)"
                                       (vector question response))
                       (my/self-grow--refresh)
                       (message "育成ノートに回答が届きました"))
                      ((or (null response) (eq response 'abort))
                       (setq my/self-grow--asking nil)
                       (message "育成ノートの相談を完了できませんでした: %s" (plist-get info :status))))))
      (error (setq my/self-grow--asking nil) (signal (car err) (cdr err))))
    (message "gptel に相談しています…")))

(defun my/self-grow--button (label function)
  (insert-text-button label 'follow-link t 'action (lambda (_) (funcall function)))
  (insert "   "))

(defun my/self-grow--enable-org-download ()
  (require 'dnd)
  (make-local-variable 'dnd-protocol-alist)
  (require 'org-download)
  (org-download-enable))

(defun my/self-grow--proposal-action-button (proposal)
  (let ((id (plist-get proposal :id)))
    (cond
     ((equal id "feature:reading-notes")
      (my/self-grow--button "PDFを選んで試す" #'my/self-grow--try-pdf-notes))
     ((my/self-grow-install-available-p id)
      (my/self-grow--button
       "導入を任せる"
       (lambda ()
         (my/self-grow-install
          (my/self-grow-ideas-entry id)
          (lambda ()
            (when (equal id "feature:org-download")
              (add-hook 'org-mode-hook #'my/self-grow--enable-org-download)
              (dolist (buffer (buffer-list))
                (with-current-buffer buffer
                  (when (derived-mode-p 'org-mode)
                    (my/self-grow--enable-org-download)))))
            (sqlite-execute (my/self-grow--db) "UPDATE proposals SET status='installed' WHERE id=?"
                            (vector id))
            (my/self-grow--refresh)))))))))

(defun my/self-grow--try-pdf-notes ()
  "Open a user-selected PDF and start the installed Org-noter."
  (unless (require 'org-noter nil t)
    (user-error "Org-noterのライブラリを読み込めません"))
  (let ((pdf (read-file-name "ノートを取りたいPDF: " nil nil t nil
                             (lambda (path)
                               (or (file-directory-p path)
                                   (string-equal-ignore-case
                                    (or (file-name-extension path) "") "pdf"))))))
    (unless (and (file-regular-p pdf) (file-readable-p pdf)
                 (string-equal-ignore-case (or (file-name-extension pdf) "") "pdf"))
      (user-error "読めるPDFを選んでください"))
    (find-file pdf)
    (call-interactively #'org-noter)))

(defun my/self-grow--render-proposal (proposal)
  (let* ((idea (my/self-grow-ideas-entry (plist-get proposal :id)))
         (url (plist-get idea :url)))
    (insert (propertize (plist-get proposal :title) 'face 'bold)
            (pcase (plist-get idea :kind)
              ('plugin "  [新しいプラグイン]")
              ('build "  [改造案]")
              ('experiment "  [今すぐ試せる]")
              (_ ""))
            (if (eq (plist-get proposal :source) 'ai) "  [AIの補足つき]" "")
            "\n" (plist-get proposal :reason)
            "\n\n" (propertize "まず試すこと\n" 'face 'bold)
            (plist-get proposal :action) "\n\n")
    (when url
      (my/self-grow--button "公式の説明を開く" (lambda () (browse-url url))))
    (my/self-grow--proposal-action-button proposal)
    (my/self-grow--button
     "試し方をコピー"
     (lambda ()
       (kill-new (string-join (delq nil (list (plist-get proposal :title)
                                             (plist-get proposal :action)
                                             url))
                             "\n"))
       (message "試し方をコピーしました")))
    (my/self-grow--button "試したい" (lambda () (my/self-grow--decide proposal 'accepted)))
    (my/self-grow--button "見送り" (lambda () (my/self-grow--decide proposal 'declined)))))

(define-derived-mode my/self-grow-mode special-mode "育成ノート"
  "Review proposals and discuss the current Emacs environment."
  (setq-local truncate-lines nil)
  (setq-local revert-buffer-function (lambda (&rest _) (my/self-grow--render)))
  (visual-line-mode 1))

(with-eval-after-load 'evil
  (evil-define-key* 'normal my/self-grow-mode-map
    (kbd "RET") #'push-button
    (kbd "<return>") #'push-button
    (kbd "TAB") #'forward-button
    (kbd "<tab>") #'forward-button
    (kbd "<backtab>") #'backward-button))

(defun my/self-grow--render ()
  (let* ((inhibit-read-only t)
         (entries (my/self-grow--proposals))
         (pending (seq-find (lambda (p) (eq (plist-get p :status) 'pending)) entries))
         (history (seq-remove (lambda (p) (eq (plist-get p :status) 'pending)) entries))
         (chats (sqlite-select (my/self-grow--db) "SELECT question,answer FROM chats ORDER BY id DESC LIMIT 5"))
         (observations (self-grow-observer-top 5)))
    (erase-buffer)
    (insert (propertize "Emacs 育成ノート\n\n" 'face 'bold)
            (propertize "新しい機能・改造案\n" 'face 'bold))
    (if pending
        (my/self-grow--render-proposal pending)
      (insert "候補集から、今の作業に合いそうな案を休憩中に1日最大1件届けます。\n")
      (my/self-grow--button "次の案を見る"
                            (lambda () (my/self-grow--suggest (my/self-grow--auto-ai-p)))))
    (insert "\n\n"
            (format "観測 %s  ·  作業モード %s\n"
                    (if self-grow-observer-mode "オン" "オフ")
                    (plist-get my/self-grow--context :mode)))
    (my/self-grow--button (if self-grow-observer-mode "観測を止める" "観測を始める")
                         (lambda () (self-grow-observer-mode (if self-grow-observer-mode -1 1))
                           (my/self-grow--refresh)))
    (my/self-grow--button (if (my/self-grow--auto-ai-p) "提案のAI補足をオフ" "提案のAI補足をオン")
                          #'my/self-grow--toggle-auto-ai)
    (my/self-grow--button "環境について相談" #'my/self-grow--ask)
    (insert "\n観測はコマンド・モードごとの回数を端末に記録します。"
            "\nAIの補足には案・モード・関心・過去の判断と感想をgptelに渡します。"
            "\n環境相談では操作回数・キー設定・直近3件の相談も使います。\n\n")
    (insert (propertize "最近の操作\n" 'face 'bold))
    (if observations
        (progn
          (dolist (o observations)
            (insert (format "%s  ·  %s  ·  %d回\n" (plist-get o :command)
                            (plist-get o :mode) (plist-get o :count))))
          (my/self-grow--button "操作回数の履歴を消す" #'my/self-grow--clear-observations)
          (insert "\n"))
      (insert "まだ記録がありません。\n"))
    (insert "\n")
    (my/self-grow--button "キー設定を試す" #'my/self-grow-bind-command)
    (my/self-grow--button "直前のキー変更を戻す" #'my/self-grow-rollback)
    (insert "\n\n")
    (when history
      (insert (propertize "最近の判断\n" 'face 'bold))
      (dolist (p (seq-take history 10))
        (insert (format "%s  %s  %s" (pcase (plist-get p :status)
                                          ('accepted "試したい")
                                          ('installed "導入済み")
                                          ('archived "旧形式")
                                          (_ "見送り"))
                        (plist-get p :title) (plist-get p :feedback)))
        (when (eq (plist-get p :status) 'accepted)
          (insert "  ")
          (my/self-grow--proposal-action-button p))
        (insert "\n"))
      (insert "\n"))
    (when chats
      (insert (propertize "最近の相談\n" 'face 'bold))
      (dolist (chat chats) (insert (propertize (car chat) 'face 'bold) "\n" (cadr chat) "\n\n")))
    (goto-char (point-min))))

(defun my/self-grow-open ()
  "Open the growth journal using the current working buffer as context."
  (interactive)
  (let ((context (if (derived-mode-p 'my/self-grow-mode) my/self-grow--context (my/self-grow--inspect))))
    (pop-to-buffer (get-buffer-create my/self-grow--buffer))
    (my/self-grow-mode)
    (setq my/self-grow--context context)
    (my/self-grow--render)))

(defun my/self-grow-initialize ()
  (self-grow-observer-initialize)
  (my/self-grow-builder-initialize)
  (when (locate-library "org-download")
    (add-hook 'org-mode-hook #'my/self-grow--enable-org-download))
  (when my/self-grow--connection
    (my/self-grow--archive-old-pending my/self-grow--connection))
  (when (timerp my/self-grow--timer) (cancel-timer my/self-grow--timer))
  (unless noninteractive
    (setq my/self-grow--timer (run-with-idle-timer 90 t #'my/self-grow--on-idle))))

(provide 'self-grow)
