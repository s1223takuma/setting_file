;;; herdr-calendar.el -*- lexical-binding: t; -*-

;; The matching CLI changes are recorded in
;; patches/herdr-calendar-manual-import.patch.

(require 'json)

(defun my/herdr-calendar--program ()
  "Return the Herdr Calendar executable."
  (or (executable-find "herdr-cal")
      (user-error "herdr-cal が見つかりません")))

(defun my/herdr-calendar--run (&rest args)
  "Run herdr-cal with ARGS and return its output."
  (with-temp-buffer
    (let ((status (apply #'process-file (my/herdr-calendar--program) nil t nil args)))
      (unless (equal status 0)
        (user-error "herdr-cal: %s" (string-trim (buffer-string))))
      (string-trim (buffer-string)))))

(defun my/herdr-calendar--available ()
  "Return Google calendars with their current Herdr settings."
  (json-parse-string (my/herdr-calendar--run "calendars" "--json")
                     :object-type 'hash-table :array-type 'list
                     :false-object nil :null-object nil))

(defun my/herdr-calendar--choose (prompt &optional configured)
  "Choose a calendar from Google with PROMPT.
If CONFIGURED is t, show only configured calendars; if nil, show
only calendars available to add."
  (let* ((calendars
          (seq-filter
           (lambda (entry)
             (if configured
                 (gethash "configured" entry)
               (and (not (gethash "configured" entry))
                    (member (gethash "access_role" entry) '("owner" "writer")))))
           (my/herdr-calendar--available)))
         (choices
          (mapcar (lambda (entry)
                    (cons (format "%s%s — %s"
                                  (gethash "name" entry)
                                  (if (gethash "import_unmanaged" entry)
                                      " [新規取り込み中]" "")
                                  (gethash "id" entry))
                          entry))
                  calendars)))
    (unless choices
      (user-error "選べるカレンダーがありません"))
    (cdr (assoc (completing-read prompt choices nil t) choices))))

(defun my/herdr-calendar-list ()
  "Show Google calendars and Herdr sync settings."
  (interactive)
  (let ((buffer (get-buffer-create "*Herdr Calendars*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (my/herdr-calendar--run "calendars") "\n")
        (special-mode)))
    (display-buffer buffer)))

(defun my/herdr-calendar-add ()
  "Choose a writable Google calendar to sync with Herdr."
  (interactive)
  (let* ((entry (my/herdr-calendar--choose "追加するカレンダー: "))
         (category (string-trim (read-string "Orgカテゴリー（空欄可）: "))))
    (message "%s" (if (string-empty-p category)
                      (my/herdr-calendar--run "calendar-add" (gethash "id" entry))
                    (my/herdr-calendar--run
                     "calendar-add" (gethash "id" entry) category)))))

(defun my/herdr-calendar-remove ()
  "Stop syncing a configured calendar without deleting its events."
  (interactive)
  (let ((entry (my/herdr-calendar--choose "同期解除するカレンダー: " t)))
    (message "%s" (my/herdr-calendar--run
                    "calendar-remove" (gethash "id" entry)))))

(defun my/herdr-calendar-set-default ()
  "Choose the default calendar for uncategorized Org tasks."
  (interactive)
  (let ((entry (my/herdr-calendar--choose "既定カレンダー: " t)))
    (message "%s" (my/herdr-calendar--run
                    "calendar-default" (gethash "id" entry)))))

(defun my/herdr-calendar-toggle-import ()
  "Toggle importing newly created Google events for one calendar."
  (interactive)
  (let* ((entry (my/herdr-calendar--choose "新規予定の取り込みを切り替えるカレンダー: " t))
         (enabled (not (gethash "import_unmanaged" entry))))
    (message "%s" (my/herdr-calendar--run
                    "calendar-import" (gethash "id" entry)
                    (if enabled "on" "off")))))

(defun my/herdr-calendar--refresh-org ()
  "Refresh the Org buffer and agenda after an external sync."
  (let* ((file (expand-file-name "tasks.org" org-directory))
         (buffer (get-file-buffer file)))
    (when (and buffer
               (not (buffer-modified-p buffer))
               (not (verify-visited-file-modtime buffer)))
      (with-current-buffer buffer
        (revert-buffer :ignore-auto :noconfirm)
        (org-element-cache-reset)))
    (when-let ((agenda (get-buffer "*Org Agenda*")))
      (with-current-buffer agenda
        (org-agenda-redo)))))

(defun my/herdr-calendar-sync ()
  "Synchronize Herdr and Google Calendar without blocking Emacs."
  (interactive)
  (when (get-process "herdr-calendar-sync")
    (user-error "Herdr Calendarはすでに同期中です"))
  (let ((buffer (get-buffer-create "*Herdr Calendar Sync*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)))
    (make-process
     :name "herdr-calendar-sync"
     :buffer buffer
     :command (list (my/herdr-calendar--program) "sync")
     :noquery t
     :sentinel
     (lambda (process _event)
       (when (memq (process-status process) '(exit signal))
         (if (zerop (process-exit-status process))
             (progn
               (my/herdr-calendar--refresh-org)
               (message "Herdr Calendarの同期が完了しました"))
           (display-warning 'herdr-calendar
                            (with-current-buffer (process-buffer process)
                              (string-trim (buffer-string))))))))
    (display-buffer buffer)))

(defun my/herdr-calendar ()
  "Choose a Herdr Calendar operation."
  (interactive)
  (pcase (completing-read
          "Herdr Calendar: "
          '("今すぐ同期" "カレンダー一覧" "カレンダー追加"
            "Google新規予定の取り込み切替" "既定カレンダー変更" "同期対象から解除")
          nil t)
    ("今すぐ同期" (my/herdr-calendar-sync))
    ("カレンダー一覧" (my/herdr-calendar-list))
    ("カレンダー追加" (my/herdr-calendar-add))
    ("Google新規予定の取り込み切替" (my/herdr-calendar-toggle-import))
    ("既定カレンダー変更" (my/herdr-calendar-set-default))
    ("同期対象から解除" (my/herdr-calendar-remove))))

(map! :leader
      :desc "Herdr Calendar" "o g" #'my/herdr-calendar)
