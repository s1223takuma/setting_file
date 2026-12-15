;;; self-grow-ideas.el --- Feature experiments for the growth journal -*- lexical-binding: t; -*-

(require 'seq)
(require 'subr-x)

(defconst my/self-grow-ideas--catalog
  '((:id "feature:org-transclusion" :kind plugin :library "org-transclusion"
     :title "授業ノートに別のOrgファイルの一節を表示する"
     :topics ("org-mode" "org-capture" "ノート" "授業" "引用" "transclusion")
     :action "org-transclusion の導入後、同じフォルダに source.org と note.org を用意します。note.org に「#+transclude: [[file:source.org]]」を1行書き、その行で M-x org-transclusion-add を実行すると元のノートが表示されます。"
     :url "https://github.com/nobiot/org-transclusion")
    (:id "feature:notebook-plot-gallery" :kind build :related-command my/notebook-open
     :title "Notebookのグラフを実験条件と並べて比較する"
     :topics ("notebook" "jupyter" "code-cells" "python" "グラフ" "可視化" "比較")
     :action "試作案です。Notebookで条件を1つ変えて図を2枚作り、別名のPNGで保存します。同じフォルダのOrgノートに条件と各 [[file:図の名前.png]] を並べ、M-x org-display-inline-images で比較します。便利ならセルから図・条件を追記する機能にします。")
    (:id "feature:org-download" :kind plugin :library "org-download"
     :title "Blenderの画像や実験グラフをOrgノートに直接入れる"
     :topics ("blender" "画像" "image-mode" "グラフ" "添付")
     :action "org-download の導入後、試験用OrgノートにFinderからPNGを1枚ドラッグします。ノートに画像リンクが入り、指定したディレクトリに画像が保存されることを確認します。ノートを配るときは画像ディレクトリも一緒に渡します。"
     :url "https://github.com/abo-abo/org-download")
    (:id "feature:verb" :kind plugin :library "verb"
     :title "OrgノートからAPIを呼び、予想と応答を並べる"
     :topics ("restclient" "web-mode" "json-mode" "http" "api" "通信" "リクエスト")
     :action "Verb の導入後、試験用Orgファイルに「* 疎通確認 :verb:」と書き、次の行に「GET https://example.org/」を置きます。その行で M-x verb-send-request-on-point-display を実行し、応答のステータスを予想と比べます。"
     :url "https://github.com/federicotdn/verb")
    (:id "feature:reading-notes" :kind experiment :available-library "org-noter"
     :title "導入済みのOrg-noterで講義PDFとノートを行き来する"
     :topics ("pdf" "doc-view" "org-noter" "資料" "論文" "注釈")
     :action "試したいPDFを開き、M-x org-noter で実験用のノートを選びます。資料側で M-x org-noter-insert-note を実行して疑問を書き、あとでそのメモから同じページに戻れるか試します。"
     :url "https://github.com/org-noter/org-noter")
    (:id "feature:blender-shots" :kind build
     :title "Blenderの試し撮りをEmacsで見比べる"
     :topics ("blender" "image-mode" "レンダー" "3d" "制作" "照明")
     :action "試作案です。Blenderで照明だけ変えた2枚の静止画を同じフォルダに保存します。Emacsで2枚を左右に開き、違いをOrgに1行残します。次の段階で、新しい画像を選ぶだけで前回の画像と並べるコマンドを作れます。")
    (:id "feature:devdocs" :kind plugin :library "devdocs"
     :title "コードの横で言語のドキュメントを引く"
     :topics ("typescript" "js-mode" "js-ts-mode" "css-mode" "python" "辞書" "リファレンス")
     :action "DevDocs の導入後、M-x devdocs-install で使う言語の文書を1つ取得します。コードに戻り、M-x devdocs-lookup で関数を1つ検索して、Emacs内で説明を読んでみます。"
     :url "https://github.com/astoff/devdocs.el")
    (:id "feature:expectation-log" :kind build
     :title "予想と違った操作を、その場で育成ノートの材料にする"
     :topics ("self-grow" "育成" "期待" "予測" "操作感" "hci")
     :action "試作案です。Orgに「期待した動き」「実際の動き」「直したいところ」を1行ずつ書く欄を作ります。次に操作で迷ったとき1件だけ記録し、後から提案の理由を説明できるか試します。続けられそうならOrg Captureのテンプレートにします。")
    (:id "feature:org-fc" :kind plugin :library "org-fc"
     :title "講義ノートの見出しを一問一答にして復習する"
     :topics ("復習" "暗記" "自習" "フラッシュカード")
     :action "macOSではGNU awkとGNU findを用意します。org-fc を導入したら M-x org-fc-demo で試し、続けられそうなら講義ノートの複製で見出しを1つカードにします。自己採点のあと次の復習日が付くか確認します。"
     :url "https://www.leonrische.me/fc/installation.html")))

(defun my/self-grow-ideas-entry (id)
  "Find catalog metadata for the stable proposal ID."
  (seq-find (lambda (entry) (equal id (plist-get entry :id)))
            my/self-grow-ideas--catalog))

(defun my/self-grow-ideas--topic (entry text)
  (when (stringp text)
    (let ((case-fold-search t))
      (seq-find (lambda (topic) (string-match-p (regexp-quote topic) text))
                (plist-get entry :topics)))))

(defun my/self-grow-ideas--feedback (entry decisions)
  ;; Explicit wishes can occur in a rejection too, e.g. "代わりにグラフがほしい".
  ;; General complaints or mere mentions of a topic aren't positive evidence.
  (seq-some
   (lambda (decision)
     (seq-some
      (lambda (clause)
        (when (and (string-match-p "見たい\\|したい\\|ほしい\\|欲しい\\|興味がある\\|が良かった" clause)
                   (not (string-match-p "不要\\|いらない\\|要らない\\|たくない\\|ほしくない" clause)))
          (my/self-grow-ideas--topic entry clause)))
      (split-string (or (plist-get decision :feedback) "") "[、。！？!?\n]+" t)))
   (seq-take decisions 15)))

(defun my/self-grow-ideas--signal (entry observations decisions context)
  "Return a score and a user-visible explanation for ENTRY."
  (let* ((interests (plist-get context :interests))
         (interest (my/self-grow-ideas--topic
                    entry (if (listp interests)
                              (mapconcat (lambda (x) (format "%s" x)) interests " ")
                            interests)))
         (feedback (my/self-grow-ideas--feedback entry decisions))
         (mode (plist-get context :mode))
         (minor (seq-find (lambda (m) (my/self-grow-ideas--topic entry (format "%s" m)))
                          (plist-get context :minor-modes)))
         (related (plist-get entry :related-command))
         (obs (seq-find
               (lambda (o)
                 (and (> (or (plist-get o :count) 0) 0)
                      (my/self-grow-ideas--topic
                       entry (format "%s %s" (plist-get o :command) (plist-get o :mode)))))
               observations)))
    (cond
     (feedback (cons 100 (format "過去の感想に「%s」についての希望がありました。" feedback)))
     ((and mode (my/self-grow-ideas--topic entry (format "%s" mode)))
      (cons 70 (format "今の作業モード %s に関連する候補です。" mode)))
     (minor (cons 60 (format "今のバッファで %s が有効です。" minor)))
     (interest (cons 50 (format "関心のある「%s」を試せる機能です。" interest)))
     (obs (cons (+ 20 (min 20 (plist-get obs :count)))
                (format "%s で %s を %d 回使った記録に関連する候補です。"
                        (plist-get obs :mode) (plist-get obs :command) (plist-get obs :count))))
     ((and related (seq-some (lambda (c) (eq related (plist-get c :command)))
                             (plist-get context :commands)))
      (cons 5 (format "現在の設定の %s を使って、手元で試作できます。" related)))
     (t (cons 0 "自己成長するEmacsの構想に沿って、次に試せる機能を選びました。")))))

(defun my/self-grow-ideas-candidate (observations decisions context)
  "Choose an unreviewed feature experiment suited to the user's CONTEXT."
  (let ((seen (mapcar (lambda (p) (plist-get p :id)) decisions))
        (best-score -1)
        candidate)
    (dolist (entry my/self-grow-ideas--catalog candidate)
      (let ((library (plist-get entry :library))
            (available (plist-get entry :available-library)))
        (unless (or (member (plist-get entry :id) seen)
                    (and library (locate-library library))
                    (and available (not (locate-library available))))
          (let* ((signal (my/self-grow-ideas--signal entry observations decisions context))
                 (score (car signal)))
            (when (> score best-score)
              (setq best-score score
                    candidate (append (list :source 'catalog :reason (cdr signal)) entry)))))))))

(provide 'self-grow-ideas)
;;; self-grow-ideas.el ends here
