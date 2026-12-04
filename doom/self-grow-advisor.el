;;; self-grow-advisor.el --- Suggest improvements from command counts -*- lexical-binding: t; -*-

(require 'seq)
(require 'json)
(require 'subr-x)
(require 'self-grow-observer)

(declare-function gptel-request "gptel-request")
(defvar gptel-tools)
(defvar gptel-context)
(defvar gptel-use-context)
(defvar gptel-use-tools)
(defvar gptel-max-tokens)

(defun my/self-grow--candidates (observations decisions)
  "Return frequently used commands with no previous proposal in DECISIONS.
OBSERVATIONS are supplied by `self-grow-observer-top' in descending order."
  (let ((seen (mapcar (lambda (item) (plist-get item :id)) decisions))
        candidates)
    (dolist (item observations (nreverse candidates))
      (let* ((command (plist-get item :command))
             (mode (plist-get item :mode))
             (count (plist-get item :count))
             ;; The same shortcut can serve several major modes.
             (id (format "shortcut:%s" command)))
        (when (and (self-grow-observer-command-p command)
                   (symbolp mode) (integerp count) (>= count 3)
                   (not (member id seen)))
          (push id seen)
          (push (list :id id :command command :mode mode :count count
                      :source 'local
                      :title (format "%s をすぐ呼べるようにする" command)
                      :reason (format "直近7日間に %s で %s を %d 回実行しました。"
                                      mode command count)
                      :action (format "%s 用に、覚えやすいショートカットを1つ登録する。"
                                      command))
                candidates))))))

(defun my/self-grow--ai-prompt (candidate decisions)
  "Describe CANDIDATE and recent user responses from DECISIONS."
  (json-encode
   (list
    (cons 'observation
          (list (cons 'command (symbol-name (plist-get candidate :command)))
                (cons 'mode (symbol-name (plist-get candidate :mode)))
                (cons 'count (plist-get candidate :count))))
    (cons 'decisions
          (vconcat
           (mapcar (lambda (d)
                     (list (cons 'command (format "%s" (plist-get d :command)))
                           (cons 'status (format "%s" (plist-get d :status)))
                           (cons 'feedback (truncate-string-to-width
                                            (or (plist-get d :feedback) "") 120))))
                   (seq-take
                    (seq-filter (lambda (d) (memq (plist-get d :status) '(accepted declined)))
                                decisions)
                    5)))))))

(defun my/self-grow--ai-proposal (response candidate)
  "Attach validated display text from RESPONSE to CANDIDATE."
  (when (and (stringp response) (<= (length response) 600))
    (let ((text (string-trim (replace-regexp-in-string "[\n\r\t]+" " " response))))
      (when (and (not (string-empty-p text)) (not (string-match-p "[[:cntrl:]]" text)))
        (let ((proposal (copy-sequence candidate)))
          (plist-put proposal :source 'ai)
          (plist-put proposal :title (format "%s の使い方を見直す" (plist-get candidate :command)))
          (plist-put proposal :action text))))))

(defun my/self-grow-suggest (observations decisions callback &optional use-ai)
  "Pass a new proposal, or nil, to CALLBACK.
OBSERVATIONS contain command, major mode and count.  DECISIONS supplies
the list of earlier proposals.  With USE-AI, ask the configured gptel
backend to suggest an improvement.  Fall back to a local proposal if
the request fails.  Model output is used only as display text."
  (let ((fallback (car (my/self-grow--candidates observations decisions))))
    (if (not (and fallback use-ai))
        (funcall callback fallback)
      (condition-case err
          (progn
            (require 'gptel)
            ;; Isolate the caller's chat, file contents, context and tools.
            (with-current-buffer (get-buffer-create " *self-grow-advisor*")
              (setq-local gptel-use-tools nil gptel-tools nil
                          gptel-use-context nil gptel-context nil
                          gptel-max-tokens 180)
              (gptel-request (my/self-grow--ai-prompt fallback decisions)
                :stream nil :transforms nil
                :system (concat "あなたはDoom Emacsの作業環境を一緒に育てる相談役です。"
                                "observationのコマンドを頻繁に使う人に向けて、作業を楽にする具体策を一つ提案してください。"
                                "decisionsにあれば過去の採否と感想も踏まえてください。"
                                "提案は日本語で一文だけ返してください。既存のキー設定や観測していない事情は断定しません。")
                :callback
                (lambda (response _info)
                  (cond
                   ((eq response 'abort) (funcall callback nil))
                   ((or (null response) (stringp response))
                    (let ((proposal (my/self-grow--ai-proposal response fallback)))
                      (unless proposal
                        (message "AIの提案を取得できなかったので、操作回数に基づく候補を表示します"))
                      (funcall callback (or proposal fallback)))))))))
        (error
         (message "AI提案に失敗したため、操作回数に基づく候補を表示します (%s)"
                  (error-message-string err))
         (funcall callback fallback))))))

(provide 'self-grow-advisor)
;;; self-grow-advisor.el ends here
