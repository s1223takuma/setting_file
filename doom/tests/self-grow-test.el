;;; self-grow-test.el --- Integration checks for the growth journal -*- lexical-binding: t; -*-

(require 'ert)
(require 'self-grow)

(ert-deftest self-grow-review-through-panel-and-restart ()
  ;; Exercise the panel actions, the actual observer/SQLite files, and the
  ;; automatic proposal schedule without contacting an inference provider.
  (let* ((dir (make-temp-file "self-grow-loop-" t))
         (my/self-grow--buffer "*育成ノート テスト*")
         (my/self-grow-journal-file (expand-file-name "journal.sqlite" dir))
         (self-grow-observer-file (expand-file-name "observer.sqlite" dir))
         (my/self-grow--connection nil)
         (self-grow-observer-mode nil)
         (self-grow-observer--pending (make-hash-table :test #'equal))
         (self-grow-observer--timer nil))
    (unwind-protect
        (save-window-excursion
          (with-temp-buffer
            (emacs-lisp-mode)
            (my/self-grow-open)
            (should (eq (plist-get my/self-grow--context :mode) 'emacs-lisp-mode))
            (should-not (file-exists-p self-grow-observer-file))
            (goto-char (point-min))
            (search-forward "観測を始める")
            (push-button (1- (point)))
            (should self-grow-observer-mode)
            (with-temp-buffer
              (emacs-lisp-mode)
              (self-grow-observer--remember-mode)
              (let ((real-this-command 'describe-function))
                (dotimes (_ 4) (self-grow-observer--observe))))
            (my/self-grow--on-idle)
            (let ((p (car (my/self-grow--proposals))))
              (should (equal (plist-get p :command) 'describe-function))
              (should (eq (plist-get p :status) 'pending)))
            (goto-char (point-min))
            (search-forward "見送り")
            (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "今の操作が好き")))
              (push-button (1- (point))))
            (sqlite-close my/self-grow--connection)
            (setq my/self-grow--connection nil)
            (my/self-grow--suggest)
            (let ((entries (my/self-grow--proposals)))
              (should (= (length entries) 1))
              (should (equal (plist-get (car entries) :feedback) "今の操作が好き"))
              (should (eq (plist-get (car entries) :status) 'declined)))))
      (self-grow-observer--detach)
      (when my/self-grow--connection (sqlite-close my/self-grow--connection))
      (when (get-buffer my/self-grow--buffer) (kill-buffer my/self-grow--buffer))
      (delete-directory dir t))))

(provide 'self-grow-test)
