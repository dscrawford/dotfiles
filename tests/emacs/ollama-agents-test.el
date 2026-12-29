;;; ollama-agents-test.el --- agent-shell Ollama section tests -*- lexical-binding: t; -*-

;; Run via tests/emacs/ollama-agents-run.sh, which extracts the elisp from
;; shared/emacs/ollama-agents.nix into $OLLAMA_AGENTS_EL.

(require 'ert)
(require 'cl-lib)
(require 'map)
(require 'seq)
(require 'subr-x)

(defmacro my/guard (_label &rest body)
  (declare (indent 1))
  `(progn ,@body))

(defvar agent-shell-mcp-servers nil)
(defvar agent-shell-agent-configs nil)
(defvar url-http-response-status nil)
(defvar url-max-redirections 30)
(defvar url-proxy-services '(("http" . "proxy.example.com:3128")))

(defun agent-shell-make-agent-config (&rest args)
  args)

(defun agent-shell--make-acp-client (&rest args)
  args)

(provide 'agent-shell)

(defun my/test--module ()
  (or (getenv "OLLAMA_AGENTS_EL")
      (error "OLLAMA_AGENTS_EL not set; run via tests/emacs/ollama-agents-run.sh")))

(defun my/test--load (base)
  "Load the module, uncached, with BASE as the agent configs it wraps."
  (setq agent-shell-agent-configs base)
  (load (my/test--module) nil t t)
  (setq my/ollama--models-cache nil))

(defun my/test--reply (body &optional status)
  "A buffer shaped like url.el's reply: STATUS (default 200), headers, blank line, BODY."
  (let ((buf (generate-new-buffer " *test-ollama-tags*")))
    (with-current-buffer buf
      (setq-local url-http-response-status (or status 200))
      (insert "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n" body))
    buf))

(defmacro my/test--with-reply (reply &rest body)
  "Run BODY with `url-retrieve-synchronously' answering the value of REPLY."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'url-retrieve-synchronously)
              (lambda (&rest _) ,reply)))
     ,@body))

(ert-deftest ollama-models-lists-pulled-model-names ()
  (my/test--load nil)
  (let (buf)
    (my/test--with-reply
        (setq buf (my/test--reply
                   "{\"models\":[{\"name\":\"qwen3:8b\",\"size\":1},{\"name\":\"qwen3-coder:30b\"}]}"))
      (should (equal (my/ollama-models) '("qwen3:8b" "qwen3-coder:30b"))))
    (should-not (buffer-live-p buf))))

(ert-deftest ollama-models-nil-when-server-down ()
  (my/test--load nil)
  (my/test--with-reply nil
    (should-not (my/ollama--fetch-models)))
  (my/test--with-reply (signal 'file-error '("connection refused"))
    (should-not (my/ollama--fetch-models))))

(ert-deftest ollama-models-nil-on-bad-reply ()
  (my/test--load nil)
  (let (buf)
    (my/test--with-reply (setq buf (my/test--reply "not json"))
      (should-not (my/ollama--fetch-models)))
    (should-not (buffer-live-p buf)))
  (my/test--with-reply (my/test--reply "{}")
    (should-not (my/ollama--fetch-models)))
  (my/test--with-reply (my/test--reply "{\"models\":[]}")
    (should-not (my/ollama--fetch-models))))

(ert-deftest ollama-models-nil-unless-status-200 ()
  (my/test--load nil)
  (my/test--with-reply (my/test--reply "{\"models\":[{\"name\":\"m\"}]}" 500)
    (should-not (my/ollama--fetch-models)))
  (my/test--with-reply (my/test--reply "{\"models\":[{\"name\":\"m\"}]}" 302)
    (should-not (my/ollama--fetch-models))))

(ert-deftest ollama-models-skips-names-that-are-not-strings ()
  (my/test--load nil)
  (my/test--with-reply
      (my/test--reply "{\"models\":[{},{\"name\":null},{\"name\":\"\"},{\"name\":3},{\"name\":\"ok\"}]}")
    (should (equal (my/ollama--fetch-models) '("ok")))))

(ert-deftest ollama-models-decodes-utf-8-names ()
  (my/test--load nil)
  (my/test--with-reply
      (let ((buf (my/test--reply "")))
        (with-current-buffer buf
          (erase-buffer)
          (set-buffer-multibyte nil)
          (insert (encode-coding-string
                   "HTTP/1.1 200 OK\r\n\r\n{\"models\":[{\"name\":\"mödel\"}]}" 'utf-8)))
        buf)
    (should (equal (my/ollama--fetch-models) '("mödel")))))

(ert-deftest ollama-models-asks-loopback-directly ()
  (my/test--load nil)
  (let (args redirections proxies)
    (cl-letf (((symbol-function 'url-retrieve-synchronously)
               (lambda (&rest received)
                 (setq args received
                       redirections url-max-redirections
                       proxies url-proxy-services)
                 nil)))
      (my/ollama--fetch-models))
    (should (equal args '("http://127.0.0.1:11434/api/tags" t t 1)))
    (should (eql redirections 0))
    (should-not proxies)))

(ert-deftest ollama-models-keeps-current-buffer ()
  (my/test--load nil)
  (with-temp-buffer
    (let ((mine (current-buffer)))
      (my/test--with-reply nil
        (my/ollama--fetch-models))
      (should (buffer-live-p mine)))))

(ert-deftest ollama-models-cached-within-ttl ()
  (my/test--load nil)
  (let ((fetches 0))
    (cl-letf (((symbol-function 'my/ollama--fetch-models)
               (lambda () (cl-incf fetches) '("m"))))
      (should (equal (my/ollama-models) '("m")))
      (should (equal (my/ollama-models) '("m")))
      (should (= fetches 1))
      (setcar my/ollama--models-cache (time-subtract nil (1+ my/ollama-models-ttl)))
      (my/ollama-models)
      (should (= fetches 2)))))

(ert-deftest ollama-models-caches-server-down-too ()
  (my/test--load nil)
  (let ((fetches 0))
    (cl-letf (((symbol-function 'my/ollama--fetch-models)
               (lambda () (cl-incf fetches) nil)))
      (my/ollama-models)
      (my/ollama-models)
      (should (= fetches 1)))))

(defun my/test--opencode-config (client)
  "CLIENT's OPENCODE_CONFIG_CONTENT, parsed."
  (let ((env (car (plist-get client :environment-variables))))
    (should (string-prefix-p "OPENCODE_CONFIG_CONTENT=" env))
    (json-parse-string (string-remove-prefix "OPENCODE_CONFIG_CONTENT=" env)
                       :object-type 'alist :array-type 'list)))

(ert-deftest ollama-agent-config-is-one-ollama-entry ()
  (my/test--load nil)
  (let* ((config (my/ollama-agent-config '("qwen3:8b" "gemma4:12b")))
         (client (funcall (plist-get config :client-maker) 'the-buffer)))
    (should (eq (plist-get config :identifier) 'ollama))
    (should (equal (plist-get config :mode-line-name) "Ollama"))
    (should (equal (plist-get client :command) "/test-opencode/bin/opencode"))
    (should (equal (plist-get client :command-params) '("acp")))
    (should (eq (plist-get client :context-buffer) 'the-buffer))))

(ert-deftest ollama-opencode-sees-only-ollama-models-each-sized-to-the-context ()
  (my/test--load nil)
  (let ((config (my/test--opencode-config (my/ollama--client '("qwen3:8b" "gemma4:12b") 'buf))))
    (should (equal (map-elt config 'enabled_providers) '("ollama")))
    (should (equal (map-nested-elt config '(provider ollama models))
                   '((qwen3:8b (limit (context . 32768) (output . 8192)))
                     (gemma4:12b (limit (context . 32768) (output . 8192))))))))

(ert-deftest ollama-default-model-is-the-configured-one-when-pulled ()
  (my/test--load nil)
  (let ((my/ollama-default-model "gemma4:12b"))
    (should (equal (map-elt (my/ollama--opencode-config '("qwen3:8b" "gemma4:12b")) 'model)
                   "ollama/gemma4:12b"))
    (should (equal (map-elt (my/ollama--opencode-config '("qwen3:8b")) 'model)
                   "ollama/qwen3:8b")))
  (let ((my/ollama-default-model nil))
    (should (equal (map-elt (my/ollama--opencode-config '("qwen3:8b" "gemma4:12b")) 'model)
                   "ollama/qwen3:8b"))))

(ert-deftest ollama-build-and-plan-ask-and-bypass-allows-everything ()
  (my/test--load nil)
  (let ((config (my/test--opencode-config (my/ollama--client '("m") 'buf))))
    (should (equal (map-elt config 'permission)
                   '((edit . "ask") (bash . "ask") (webfetch . "ask"))))
    (should (equal (map-nested-elt config '(agent bypass mode)) "primary"))
    (should (seq-every-p (lambda (rule) (equal (cdr rule) "allow"))
                         (map-nested-elt config '(agent bypass permission))))
    (should (seq-set-equal-p (mapcar #'car (map-nested-elt config '(agent bypass permission)))
                             '(edit bash webfetch external_directory doom_loop)))))

(ert-deftest ollama-client-escapes-model-in-json ()
  (my/test--load nil)
  (let ((config (my/test--opencode-config (my/ollama--client '("a\"b\\c") 'buf))))
    (should (equal (map-elt config 'model) "ollama/a\"b\\c"))
    (should (equal (mapcar #'car (map-nested-elt config '(provider ollama models)))
                   '(a\"b\\c)))))

(ert-deftest ollama-agent-config-offers-only-scooter ()
  (my/test--load nil)
  (let ((agent-shell-mcp-servers '(((name . "ruflo") (command . "ruflo-mcp"))
                                   ((name . "scooter") (command . "scooter-mcp"))
                                   ((name . "web-search") (command . "npx")))))
    (should (equal (plist-get (my/ollama-agent-config '("m")) :mcp-servers)
                   '(((name . "scooter") (command . "scooter-mcp"))))))
  (let ((agent-shell-mcp-servers '(((name . "ruflo")))))
    (should-not (plist-get (my/ollama-agent-config '("m")) :mcp-servers))))

(ert-deftest ollama-section-is-one-entry-after-function-base ()
  (my/test--load (lambda () '(claude scooter)))
  (cl-letf (((symbol-function 'my/ollama-models) (lambda () '("a" "b"))))
    (let ((configs (funcall agent-shell-agent-configs)))
      (should (equal (seq-take configs 2) '(claude scooter)))
      (should (equal (mapcar (lambda (maker) (plist-get (funcall maker) :identifier))
                             (seq-drop configs 2))
                     '(ollama))))))

(ert-deftest ollama-section-absent-when-nothing-pulled ()
  (my/test--load '(claude))
  (cl-letf (((symbol-function 'my/ollama-models) (lambda () nil)))
    (should (equal (funcall agent-shell-agent-configs) '(claude)))))

(ert-deftest ollama-section-reload-does-not-wrap-itself ()
  (dolist (base (list '(claude) (lambda () '(claude))))
    (my/test--load base)
    (load (my/test--module) nil t t)
    (cl-letf (((symbol-function 'my/ollama-models) (lambda () '("a"))))
      (should (equal (length (funcall agent-shell-agent-configs)) 2)))))

;;; ollama-agents-test.el ends here
