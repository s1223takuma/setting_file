;;; workflows.el -*- lexical-binding: t; -*-

;; test.orgで優先度の高い開発ワークフロー。

(defcustom my/markdown-pdf-command
  (expand-file-name "~/Desktop/.mac_setting/cross-platform/md-to-pdf/md-to-pdf")
  "MarkdownをPDFへ変換するコマンド。"
  :type 'file
  :group 'markdown)

(defvar my/markdown-pdf--jobs (make-hash-table :test #'equal)
  "変換中のMarkdownファイルとprocessの対応。")

(defvar-local my/markdown-pdf--show-next nil
  "次にPDFが生成できたときにプレビューを開く。")

(defun my/markdown-pdf--display (pdf-file show)
  "PDF-FILEを再読込し、SHOWが非nilなら右側に表示する。"
  (let ((buffer (find-buffer-visiting pdf-file)))
    (when buffer
      (with-current-buffer buffer
        (revert-buffer nil t)))
    (when show
      (display-buffer
       (or buffer (find-file-noselect pdf-file))
       '((display-buffer-in-direction)
         (direction . right)
         (window-width . 0.48))))))

(defun my/markdown-pdf--report-error (log)
  "Report the conversion failure and where to read LOG."
  (let ((mermaid-error
         (and (buffer-live-p log)
              (with-current-buffer log
                (save-excursion
                  (goto-char (point-min))
                  (re-search-forward "Parse error on line" nil t))))))
    (message "%s。ログ: %s"
             (if mermaid-error
                 "Mermaidの構文エラーでPDFを更新できませんでした"
               "PDF変換に失敗しました")
             (or (and (buffer-live-p log) (buffer-name log)) "なし"))))

(defun my/markdown-pdf--finished (process _event)
  "PDF変換PROCESSの完了後にプレビューを更新する。"
  (let ((input (process-get process 'my/markdown-pdf-input))
        (show (process-get process 'my/markdown-pdf-show)))
    (when (and (memq (process-status process) '(exit signal))
               (eq process (gethash input my/markdown-pdf--jobs)))
      (remhash input my/markdown-pdf--jobs)
      (cond
       ((process-get process 'my/markdown-pdf-pending)
        (my/markdown-pdf--request input show))
       ((and (eq (process-status process) 'exit)
             (= (process-exit-status process) 0)
             (file-exists-p (process-get process 'my/markdown-pdf-output)))
        (when-let ((source (find-buffer-visiting input)))
          (with-current-buffer source (setq my/markdown-pdf--show-next nil)))
        (my/markdown-pdf--display (process-get process 'my/markdown-pdf-output) show))
       (t (my/markdown-pdf--report-error (process-buffer process)))))))

(defun my/markdown-pdf--request (markdown-file &optional show)
  "MARKDOWN-FILEのPDFを非同期で生成し、SHOWが非nilなら表示する。"
  (when (and markdown-file
             (file-exists-p markdown-file)
             (not (file-remote-p markdown-file)))
    (let* ((input (file-truename markdown-file))
           (running (gethash input my/markdown-pdf--jobs)))
      (cond
       (running
        (process-put running 'my/markdown-pdf-pending t)
        (when show (process-put running 'my/markdown-pdf-show t)))
       ((not (file-executable-p my/markdown-pdf-command))
        (display-warning
         'markdown-pdf
         (format "md-to-pdfが見つかりません: %s" my/markdown-pdf-command)))
       (t
        (let* ((pdf-file (concat (file-name-sans-extension input) ".pdf"))
               (log-buffer
                (get-buffer-create
                 (format "*markdown-pdf: %s*" (abbreviate-file-name input)))))
          (with-current-buffer log-buffer
            (erase-buffer))
          (condition-case err
              (let ((process
                     (make-process
                      :name "markdown-pdf"
                      :buffer log-buffer
                      :noquery t
                      :command (list my/markdown-pdf-command input)
                      :sentinel #'my/markdown-pdf--finished)))
                (process-put process 'my/markdown-pdf-input input)
                (process-put process 'my/markdown-pdf-output pdf-file)
                (process-put process 'my/markdown-pdf-show show)
                (puthash input process my/markdown-pdf--jobs))
            (error
             (display-warning 'markdown-pdf (error-message-string err))))))))))

(define-minor-mode my/markdown-pdf-preview-mode
  "このMarkdownバッファを保存するたびにPDFを更新する。"
  :lighter " PDF"
  (if my/markdown-pdf-preview-mode
      (add-hook 'after-save-hook #'my/markdown-pdf--on-save nil t)
    (remove-hook 'after-save-hook #'my/markdown-pdf--on-save t)
    (setq my/markdown-pdf--show-next nil)))

(defun my/markdown-pdf--on-save ()
  (when my/markdown-pdf-preview-mode
    (my/markdown-pdf--request buffer-file-name my/markdown-pdf--show-next)))

(defun my/markdown-pdf-build ()
  "現在のMarkdownをPDFにして右側に表示し、今後の保存にも追従する。"
  (interactive)
  (unless (derived-mode-p 'markdown-mode)
    (user-error "Markdown bufferで実行してください"))
  (unless (and buffer-file-name (not (file-remote-p buffer-file-name)))
    (user-error "ローカルのMarkdownファイルを開いてください"))
  (when (or (buffer-modified-p) (not (file-exists-p buffer-file-name)))
    (let ((my/markdown-pdf-preview-mode nil))
      (save-buffer)))
  (my/markdown-pdf-preview-mode 1)
  (setq my/markdown-pdf--show-next t)
  (my/markdown-pdf--request buffer-file-name t))

(map! :after markdown-mode
      :map (markdown-mode-map gfm-mode-map)
      :localleader
      :desc "Start PDF preview" "P" #'my/markdown-pdf-build)

(defconst my/terminal-workspace-name "Terminal")
(defconst my/terminal-workspace-buffer-name "*terminal-workspace*")

(defun my/terminal-workspace-open ()
  "Terminal workspaceへ移動し、vtermを表示する。"
  (interactive)
  (unless (fboundp 'vterm)
    (user-error "vtermが利用できません"))
  (if (bound-and-true-p persp-mode)
      (+workspace-switch my/terminal-workspace-name t)
    (message "workspaceが無効のため、現在の画面でterminalを開きます"))
  (let ((buffer (get-buffer my/terminal-workspace-buffer-name)))
    (if (buffer-live-p buffer)
        (switch-to-buffer buffer)
      (let ((default-directory (expand-file-name "~/")))
        (vterm my/terminal-workspace-buffer-name)))))

(defun my/terminal-workspace-prepare (&optional frame)
  "起動後にterminal workspaceを用意し、元の画面へ戻る。"
  (when (and (frame-live-p (or frame (selected-frame)))
             (display-graphic-p (or frame (selected-frame)))
             (bound-and-true-p persp-mode)
             (not (+workspace-exists-p my/terminal-workspace-name)))
    (with-selected-frame (or frame (selected-frame))
      (let ((original (+workspace-current-name)))
        (condition-case err
            (unwind-protect
                (my/terminal-workspace-open)
              (when original
                (+workspace-switch original)))
          (error
           (display-warning 'terminal-workspace (error-message-string err))))))))

(defun my/terminal-workspace-schedule (&optional frame)
  "UI初期化後にterminal workspaceの準備を予約する。"
  (let ((target (or frame (selected-frame))))
    (run-with-idle-timer 1 nil #'my/terminal-workspace-prepare target)))

(add-hook 'emacs-startup-hook #'my/terminal-workspace-schedule)
(add-hook 'after-make-frame-functions #'my/terminal-workspace-schedule)

(defun my/sql-open-terminal-side ()
  "SQLファイルを開いたら、同じディレクトリのvtermを右側に表示する。"
  (when (and buffer-file-name
             (string-equal (downcase (or (file-name-extension buffer-file-name) ""))
                           "sql")
             (derived-mode-p 'sql-mode)
             (display-graphic-p)
             (not (file-remote-p buffer-file-name)))
    (let* ((file buffer-file-name)
           (name (format "*sql:%s:%s*"
                         (file-name-base file)
                         (substring (secure-hash 'sha1 file) 0 6)))
           (buffer (get-buffer-create name)))
      (condition-case err
          (progn
            (with-current-buffer buffer
              (setq default-directory (file-name-directory file))
              (unless (derived-mode-p 'vterm-mode)
                (vterm-mode)))
            (let ((window
                   (display-buffer-in-side-window
                    buffer '((side . right)
                             (slot . 0)
                             (window-width . 0.38)))))
              (set-window-dedicated-p window t)))
        (error
         (display-warning 'sql-terminal (error-message-string err)))))))

(add-hook 'find-file-hook #'my/sql-open-terminal-side)

(provide 'workflows)
