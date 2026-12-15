;;; eaf-browser.el -*- lexical-binding: t; -*-

;; EAF 本体とブラウザは ~/.config/emacs/eaf/ に置く。
;; 配布wheelを揃えた .venv-qt があれば、Homebrew のQtから切り離す。
(defun my/eaf--bundled-qt-environment (environment)
  "Let the EAF child process use the Qt plugins bundled with PyQt."
  (seq-remove (lambda (entry)
                (or (string-prefix-p "QT_PLUGIN_PATH=" entry)
                    (string-prefix-p "QT_QPA_PLATFORM_PLUGIN_PATH=" entry)))
              environment))

(let* ((eaf-dir (expand-file-name "eaf/" doom-emacs-dir))
       (bundled-python (expand-file-name ".venv-qt/bin/python" eaf-dir))
       (bundled-p (file-executable-p bundled-python))
       (python (if bundled-p bundled-python
                 (expand-file-name ".venv/bin/python" eaf-dir)))
       (brew-qt-platform "/opt/homebrew/opt/qtbase/share/qt/plugins/platforms"))
  (when (and (file-readable-p (expand-file-name "eaf.el" eaf-dir))
             (file-readable-p (expand-file-name "app/browser/eaf-browser.el" eaf-dir))
             (file-executable-p python))
    (add-to-list 'load-path eaf-dir)
    (require 'eaf)
    (require 'eaf-browser)
    (if bundled-p
        (advice-add 'eaf--build-process-environment :filter-return
                    #'my/eaf--bundled-qt-environment)
      (advice-remove 'eaf--build-process-environment #'my/eaf--bundled-qt-environment)
      (when (file-exists-p (expand-file-name "libqcocoa.dylib" brew-qt-platform))
        (setenv "QT_QPA_PLATFORM_PLUGIN_PATH" brew-qt-platform)))
    (setq eaf-python-command python)))

;; EAF がキーを受け取る前に Evil の通常モードが文字を奪わないようにする。
;; ブラウザ内の f/j/k などの操作キーは EAF のキーマップが処理する。
(after! evil
  (evil-set-initial-state 'eaf-mode 'emacs))

(defun my/open-web-in-emacs ()
  "EAF ブラウザで URL または検索語を開く。"
  (interactive)
  (unless (display-graphic-p)
    (user-error "EAF ブラウザは GUI 版 Emacs で使ってください"))
  (unless (fboundp 'eaf-open-browser)
    (user-error "EAF ブラウザが未インストールです"))
  (call-interactively #'eaf-open-browser))

(map! :leader
      :desc "Open web in Emacs"
      "o w" #'my/open-web-in-emacs)

(provide 'my-eaf-browser)
