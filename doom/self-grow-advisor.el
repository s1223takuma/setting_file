;;; self-grow-advisor.el --- Explain ideas for this Emacs -*- lexical-binding: t; -*-

(require 'seq)
(require 'json)
(require 'subr-x)
(require 'self-grow-ideas)

(declare-function gptel-request "gptel-request")
(defvar gptel-tools)
(defvar gptel-context)
(defvar gptel-use-context)
(defvar gptel-use-tools)
(defvar gptel-max-tokens)

(defun my/self-grow--ai-prompt (candidate decisions context)
  "Describe CANDIDATE, recent DECISIONS and the work CONTEXT."
  (json-encode
   `((idea . ((title . ,(plist-get candidate :title))
              (reason . ,(plist-get candidate :reason))
              (trial . ,(plist-get candidate :action))))
     (mode . ,(symbol-name (plist-get context :mode)))
     (interests . ,(vconcat (plist-get context :interests)))
     (decisions
      . ,(vconcat
          (mapcar (lambda (d)
                    `((title . ,(plist-get d :title))
                      (status . ,(symbol-name (plist-get d :status)))
                      (feedback . ,(truncate-string-to-width (or (plist-get d :feedback) "") 120))))
                  (seq-take (seq-filter (lambda (d) (memq (plist-get d :status) '(accepted declined installed)))
                                        decisions)
                            5)))))))

(defun my/self-grow--ai-proposal (response candidate)
  "Attach a display-only explanation from RESPONSE to CANDIDATE."
  (let ((text (and (stringp response) (<= (length response) 300)
                   (string-trim (replace-regexp-in-string "[\n\r\t]+" " " response)))))
    (when (and text (not (string-empty-p text)) (not (string-match-p "[[:cntrl:]]" text)))
      (let ((proposal (copy-sequence candidate)))
        (plist-put proposal :source 'ai)
        (plist-put proposal :reason (concat (plist-get candidate :reason) "\nAIの補足  " text))))))

(defun my/self-grow-suggest (observations decisions callback &optional use-ai context)
  "Pass one feature or workflow idea to CALLBACK.
Choose from the catalog using OBSERVATIONS, past DECISIONS and CONTEXT.
When USE-AI is non-nil, let gptel explain a use for the selected idea.
The source and trial steps are kept from the catalog."
  (let ((candidate (my/self-grow-ideas-candidate observations decisions context)))
    (if (not (and candidate use-ai))
        (funcall callback candidate)
      (condition-case err
          (progn
            (require 'gptel)
            (with-current-buffer (get-buffer-create " *self-grow-advisor*")
              (setq-local gptel-use-tools nil gptel-tools nil
                          gptel-use-context nil gptel-context nil
                          gptel-max-tokens 140)
              (gptel-request (my/self-grow--ai-prompt candidate decisions context)
                :stream nil :transforms nil
                :system (concat "提示されたEmacsの機能を、本人の関心や過去の判断に沿って使う例を日本語で一文だけ書いてください。"
                                "渡された機能の範囲を守り、新しいパッケージ名、キー、コマンド、URL、導入手順は書かないでください。")
                :callback
                (lambda (response _info)
                  (cond
                   ((eq response 'abort) (funcall callback nil))
                   ((or (null response) (stringp response))
                    (funcall callback (or (my/self-grow--ai-proposal response candidate) candidate))))))))
        (error
         (message "gptelの補足を取得できませんでした (%s)" (error-message-string err))
         (funcall callback candidate))))))

(provide 'self-grow-advisor)
;;; self-grow-advisor.el ends here
