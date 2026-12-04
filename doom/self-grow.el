;;; self-grow.el --- Improve Doom Emacs together -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'button)
(require 'sqlite)
(require 'self-grow-observer)
(require 'self-grow-advisor)
(require 'self-grow-builder)
(declare-function gptel-request "gptel-request")
(declare-function evil-define-key* "evil-core")

(defvar my/self-grow-journal-file
  (expand-file-name "self-grow/journal.sqlite"
                    (if (boundp 'doom-data-dir) doom-data-dir user-emacs-directory)))
(defvar my/self-grow--connection nil)
(defvar my/self-grow--timer nil)
(defvar my/self-grow--request nil)
(defvar my/self-grow--asking nil)
(defvar-local my/self-grow--context nil)
(defconst my/self-grow--buffer "*Emacs 育成ノート*")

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

(defun my/self-grow--try-shortcut (proposal)
  (when (and (my/self-grow-bind-command (plist-get proposal :command))
             (eq (plist-get proposal :source) 'local))
    (sqlite-execute (my/self-grow--db)
                    "UPDATE proposals SET status='accepted',feedback=? WHERE id=? AND status='pending'"
                    (vector "提案からキー設定を適用" (plist-get proposal :id)))
    (my/self-grow--refresh)))

(defun my/self-grow--suggest (&optional ai quiet)
  (if my/self-grow--request
      (unless quiet (message "改善提案を待っています"))
    (let* ((entries (my/self-grow--proposals))
           (pending (seq-find (lambda (p) (eq (plist-get p :status) 'pending)) entries)))
      (cond
       (pending (unless quiet (message "育成ノートに未確認の提案があります")))
       ((and quiet entries (< (- (float-time) (plist-get (car entries) :created)) 86400)) nil)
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
                   (message "新しい提案はまだありません。観測をオンにして、同じ操作を何度か使ってみてください")))
                 (my/self-grow--refresh))
               ai)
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
  (when (and (bound-and-true-p self-grow-observer-mode) (not (active-minibuffer-window)))
    (condition-case err (my/self-grow--suggest (my/self-grow--auto-ai-p) t)
      (error (message "育成ノート: %s" (error-message-string err))))))

(defun my/self-grow--inspect ()
  "Describe the environment without reading editing contents."
  (let ((commands '(my/project-home-open my/notebook-open my/notebook-console my/herdr-calendar
                    my/open-web-in-emacs my/markdown-pdf-build org-agenda magit-status)))
    (list :emacs emacs-version :mode major-mode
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
    (insert (propertize "Emacs 育成ノート\n" 'face 'bold)
            (format "観測 %s  ·  作業モード %s\n"
                    (if self-grow-observer-mode "オン" "オフ")
                    (plist-get my/self-grow--context :mode)))
    (my/self-grow--button (if self-grow-observer-mode "観測を止める" "観測を始める")
                         (lambda () (self-grow-observer-mode (if self-grow-observer-mode -1 1))
                           (my/self-grow--refresh)))
    (my/self-grow--button (if (my/self-grow--auto-ai-p) "自動AI提案をオフにする" "自動AI提案をオンにする")
                          #'my/self-grow--toggle-auto-ai)
    (my/self-grow--button "環境について相談" #'my/self-grow--ask)
    (insert "\n観測はコマンド・モードごとの回数を端末に記録します。"
            "\nAI提案は操作回数・過去の判断と感想をgptelに渡します。自動提案は1日最大1件です。"
            "\n環境相談には上記と現在のモード・機能・キー設定、直近3件の相談も使います。\n\n")
    (insert (propertize "改善提案\n" 'face 'bold))
    (if pending
        (progn
          (insert (format "%s  [%s]\n%s\n%s\n"
                          (plist-get pending :title) (if (eq (plist-get pending :source) 'ai) "AI" "ローカル")
                          (plist-get pending :reason) (plist-get pending :action)))
          (my/self-grow--button "採用を記録" (lambda () (my/self-grow--decide pending 'accepted)))
          (my/self-grow--button "見送り" (lambda () (my/self-grow--decide pending 'declined)))
          (when (commandp (plist-get pending :command))
            (my/self-grow--button "この操作のキー設定を試す"
                                 (lambda () (my/self-grow--try-shortcut pending)))))
      (insert "よく使う操作が見つかると、休憩中にここに提案が届きます。\n")
      (my/self-grow--button "操作から提案" #'my/self-grow--suggest)
      (my/self-grow--button "AIに提案を頼む" (lambda () (my/self-grow--suggest t))))
    (insert "\n\n")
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
        (insert (format "%s  %s  %s\n" (if (eq (plist-get p :status) 'accepted) "採用" "見送り")
                        (plist-get p :title) (plist-get p :feedback))))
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
  (when (timerp my/self-grow--timer) (cancel-timer my/self-grow--timer))
  (unless noninteractive
    (setq my/self-grow--timer (run-with-idle-timer 90 t #'my/self-grow--on-idle))))

(provide 'self-grow)
