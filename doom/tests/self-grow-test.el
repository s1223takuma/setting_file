;;; self-grow-test.el --- Integration checks for the growth journal -*- lexical-binding: t; -*-

(require 'ert)
(require 'self-grow)

(ert-deftest self-grow-review-ideas-through-panel-and-restart ()
  ;; Check migration, review and the next suggestion with observation off.
  (let* ((dir (make-temp-file "self-grow-loop-" t))
         (my/self-grow--buffer "*育成ノート テスト*")
         (my/self-grow-journal-file (expand-file-name "journal.sqlite" dir))
         (self-grow-observer-file (expand-file-name "observer.sqlite" dir))
         (my/self-grow--connection nil)
         (self-grow-observer-mode nil)
         first-id)
    (unwind-protect
        (save-window-excursion
          (my/self-grow--remember
           '(:id "shortcut:exit-minibuffer" :title "Old shortcut" :reason "" :action ""
             :command exit-minibuffer :mode org-mode :source local))
          (sqlite-close my/self-grow--connection)
          (setq my/self-grow--connection nil)
          (with-temp-buffer
            (org-mode)
            (my/self-grow-open)
            (should (eq (plist-get my/self-grow--context :mode) 'org-mode))
            (should-not (file-exists-p self-grow-observer-file))
            (should (eq 'archived (plist-get (car (my/self-grow--proposals)) :status)))
            (my/self-grow--on-idle)
            (let ((p (car (my/self-grow--proposals))))
              (setq first-id (plist-get p :id))
              (should (string-prefix-p "feature:" first-id))
              (should-not (plist-get p :command))
              (should (eq (plist-get p :status) 'pending)))
            (goto-char (point-min))
            (search-forward "見送り")
            (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "今の操作が好き")))
              (push-button (1- (point))))
            (sqlite-close my/self-grow--connection)
            (setq my/self-grow--connection nil)
            (my/self-grow--suggest)
            (let* ((entries (my/self-grow--proposals))
                   (previous (seq-find (lambda (entry) (equal (plist-get entry :id) first-id))
                                       entries)))
              (should (= (length entries) 3))
              (should (equal (plist-get previous :feedback) "今の操作が好き"))
              (should (eq (plist-get previous :status) 'declined))
              (should (eq (plist-get (car entries) :status) 'pending)))))
      (when my/self-grow--connection (sqlite-close my/self-grow--connection))
      (when (get-buffer my/self-grow--buffer) (kill-buffer my/self-grow--buffer))
      (delete-directory dir t))))

(provide 'self-grow-test)
