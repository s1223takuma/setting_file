;;; self-grow-observer.el --- Local command usage for self-grow -*- lexical-binding: t; -*-

(require 'sqlite)

(defvar self-grow-observer-file
  (expand-file-name "self-grow/observer.sqlite"
                    (or (bound-and-true-p doom-data-dir) user-emacs-directory))
  "Private SQLite file for the preference and daily command totals.")

(defvar self-grow-observer-mode)
(defvar self-grow-observer--pending (make-hash-table :test #'equal))
(defvar self-grow-observer--generation nil)
(defvar self-grow-observer--timer nil)
(defvar self-grow-observer--source-mode nil)

(defmacro self-grow-observer--with-db (db &rest body)
  (declare (indent 1))
  `(let ((,db (sqlite-open self-grow-observer-file)))
     (unwind-protect (progn ,@body) (sqlite-close ,db))))

(defun self-grow-observer--setup ()
  (unless (sqlite-available-p)
    (user-error "このEmacsではSQLiteを利用できません"))
  (let ((dir (file-name-directory self-grow-observer-file)))
    (unless (file-directory-p dir)
      (make-directory dir t)
      (set-file-modes dir #o700)))
  (self-grow-observer--with-db db
    (set-file-modes self-grow-observer-file #o600)
    (with-sqlite-transaction db
      (sqlite-execute db "CREATE TABLE IF NOT EXISTS prefs
         (id INTEGER PRIMARY KEY CHECK (id=1), enabled INTEGER, generation INTEGER)")
      (sqlite-execute db "INSERT OR IGNORE INTO prefs VALUES (1, 0, 0)")
      (sqlite-execute db "CREATE TABLE IF NOT EXISTS counts
         (day TEXT, command TEXT, mode TEXT, n INTEGER, PRIMARY KEY (day, command, mode))"))))

(defun self-grow-observer--remember-mode ()
  ;; Keep the originating mode even for commands that visit another buffer.
  ;; Recursive minibuffer input must not replace the outer M-x context.
  (when (zerop (recursion-depth))
    (setq self-grow-observer--source-mode
          (and self-grow-observer-mode (not (minibufferp))
               (not executing-kbd-macro) major-mode))))

(defun self-grow-observer-command-p (command)
  "Return non-nil for commands that can be useful as workflow observations."
  (and command (symbolp command) (commandp command)
       (let ((name (symbol-name command)))
         (and (<= (length name) 100)
              (not (string-match-p
                    (rx (or "self-insert" "quoted-insert" "printing-char"
                            (seq bos (or "evil-" "mouse-" "mwheel-" "pixel-scroll-"
                                         "my/self-grow-" "self-grow-" "digit-argument"))))
                    name))
              (not (memq command
                         '(next-line previous-line forward-char backward-char forward-word backward-word
                           move-beginning-of-line move-end-of-line beginning-of-line end-of-line
                           scroll-up-command scroll-down-command recenter-top-bottom universal-argument
                           newline newline-and-indent electric-newline-and-maybe-indent delete-char
                           delete-backward-char backward-delete-char-untabify kill-line kill-region
                           yank undo undo-redo keyboard-quit execute-extended-command)))))))

(defun self-grow-observer--observe ()
  ;; After M-x returns, real-this-command identifies the selected command.
  (when (and self-grow-observer-mode (zerop (recursion-depth)) self-grow-observer--source-mode
             (self-grow-observer-command-p real-this-command))
    (let* ((key (cons real-this-command self-grow-observer--source-mode))
           (count (gethash key self-grow-observer--pending)))
      (when (or count (< (hash-table-count self-grow-observer--pending) 512))
        (puthash key (1+ (or count 0)) self-grow-observer--pending)))))

(defun self-grow-observer--detach ()
  (remove-hook 'pre-command-hook #'self-grow-observer--remember-mode)
  (remove-hook 'post-command-hook #'self-grow-observer--observe)
  (remove-hook 'kill-emacs-hook #'self-grow-observer--periodic-flush)
  (when (timerp self-grow-observer--timer)
    (cancel-timer self-grow-observer--timer))
  (setq self-grow-observer--timer nil
        self-grow-observer--generation nil
        self-grow-observer--source-mode nil
        self-grow-observer-mode nil)
  (clrhash self-grow-observer--pending))

(defun self-grow-observer--flush ()
  (when (and self-grow-observer-mode
             (> (hash-table-count self-grow-observer--pending) 0))
    (self-grow-observer--with-db db
      (with-sqlite-transaction db
        (let ((prefs (car (sqlite-select db "SELECT enabled, generation FROM prefs"))))
          (cond
           ((zerop (car prefs)) (self-grow-observer--detach))
           ;; Another Emacs cleared the history or disabled the observer.
           ;; Discard earlier buffered observations rather than replay them.
           ((not (equal (cadr prefs) self-grow-observer--generation))
            (setq self-grow-observer--generation (cadr prefs)))
           (t
            (maphash
             (lambda (key count)
               (sqlite-execute
                db "INSERT INTO counts VALUES (date('now','localtime'), ?, ?, ?)
                      ON CONFLICT (day, command, mode) DO UPDATE SET n=n+excluded.n"
                (vector (symbol-name (car key)) (symbol-name (cdr key)) count)))
             self-grow-observer--pending)
            (sqlite-execute db "DELETE FROM counts WHERE day < date('now','localtime','-6 days')")
            (sqlite-execute db "DELETE FROM counts WHERE rowid IN
               (SELECT rowid FROM counts ORDER BY day DESC, n DESC, rowid LIMIT -1 OFFSET 2048)"))))))
    ;; On SQLite errors the transaction rolls back and these counts stay in
    ;; memory for the next timer tick.
    (clrhash self-grow-observer--pending)))

(defun self-grow-observer--periodic-flush ()
  (condition-case err (self-grow-observer--flush)
    (error (message "操作回数の保存を保留しました (%s)" (error-message-string err)))))

(defun self-grow-observer--start (generation)
  (setq self-grow-observer-mode t self-grow-observer--generation generation)
  (add-hook 'pre-command-hook #'self-grow-observer--remember-mode)
  (add-hook 'post-command-hook #'self-grow-observer--observe)
  (add-hook 'kill-emacs-hook #'self-grow-observer--periodic-flush)
  (unless (timerp self-grow-observer--timer)
    (setq self-grow-observer--timer
          (run-at-time 60 60 #'self-grow-observer--periodic-flush))))

(define-minor-mode self-grow-observer-mode
  "このEmacsでコマンド名とモード別の利用回数を記録する。"
  :global t :group 'convenience
  (if self-grow-observer-mode
      (condition-case err
          (progn
            (self-grow-observer--setup)
            (self-grow-observer--with-db db
              (sqlite-execute db "UPDATE prefs SET enabled=1")
              (self-grow-observer--start (caar (sqlite-select db "SELECT generation FROM prefs")))))
        (error (self-grow-observer--detach) (signal (car err) (cdr err))))
    (unwind-protect
        (when (file-exists-p self-grow-observer-file)
          ;; define-minor-mode has already set the mode variable to nil.
          (let ((self-grow-observer-mode t)) (self-grow-observer--flush))
          (self-grow-observer--with-db db
            (sqlite-execute db "UPDATE prefs SET enabled=0, generation=generation+1 WHERE enabled=1")))
      (self-grow-observer--detach))))

(defun self-grow-observer-initialize ()
  "Resume collection only after an earlier explicit opt-in."
  (when (and (not self-grow-observer-mode) (file-exists-p self-grow-observer-file))
    (condition-case err
        (self-grow-observer--with-db db
          (when-let ((row (car (sqlite-select db "SELECT generation FROM prefs WHERE enabled=1"))))
            (self-grow-observer--start (car row))))
      (error (display-warning 'self-grow (error-message-string err))))))

(defun self-grow-observer-top (&optional limit)
  "Return the most used LIMIT command/mode pairs over the last seven days.
Each result is a plist with :command and :mode symbols, and :count."
  (when (file-exists-p self-grow-observer-file)
    (self-grow-observer--flush)
    (self-grow-observer--with-db db
      (mapcar (lambda (row)
                (list :command (intern (nth 0 row))
                      :mode (intern (nth 1 row)) :count (nth 2 row)))
              (sqlite-select db "SELECT command, mode, SUM(n) AS total FROM counts
                     WHERE day >= date('now','localtime','-6 days')
                     GROUP BY command, mode ORDER BY total DESC, command, mode LIMIT ?"
                             (vector (max 0 (or limit 10))))))))

(defun self-grow-observer-clear ()
  "操作回数の履歴を削除する。収集のオン・オフはそのまま。"
  (interactive)
  (when (or (not (called-interactively-p 'interactive))
            (yes-or-no-p "これまで記録した操作回数を削除しますか？ "))
    (when (file-exists-p self-grow-observer-file)
      (self-grow-observer--with-db db
        (with-sqlite-transaction db
          (sqlite-execute db "DELETE FROM counts")
          (sqlite-execute db "UPDATE prefs SET generation=generation+1")
          (setq self-grow-observer--generation
                (caar (sqlite-select db "SELECT generation FROM prefs"))))))
    (clrhash self-grow-observer--pending)))

(provide 'self-grow-observer)
;;; self-grow-observer.el ends here
