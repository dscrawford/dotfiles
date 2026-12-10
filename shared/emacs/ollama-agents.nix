# shared/emacs/ollama-agents.nix
# The agent-shell picker's Ollama entry: opencode over the local Ollama server
# (shared/home/ollama.nix), its model picker listing every pulled model.
# default.el is dynamically bound, so no lambda here may close over a local.
{ pkgs, contextLength, defaultModel }:

''
  (defconst my/ollama-tags-url "http://127.0.0.1:11434/api/tags")
  (defconst my/ollama-models-ttl 30)
  (defconst my/ollama-context-length ${toString contextLength})
  (defconst my/ollama-output-limit (/ my/ollama-context-length 4))
  (defvar my/ollama-default-model ${if defaultModel == null then "nil" else builtins.toJSON defaultModel}
    "Model new Ollama sessions start on when it is pulled; else the first pulled.")

  (defvar my/ollama--models-cache nil
    "(TIME . MODELS) from the last `my/ollama--fetch-models'.")

  (defvar my/ollama--base-agent-configs nil
    "The agent configs the Ollama section is appended to.")

  (defvar url-http-response-status)
  (defvar url-max-redirections)
  (defvar url-proxy-services)

  (defun my/ollama--fetch-models ()
    "Ask the local Ollama server which models it has pulled; nil on any failure."
    (when-let* ((buf (let ((url-max-redirections 0)
                           (url-proxy-services nil))
                       (ignore-errors (url-retrieve-synchronously my/ollama-tags-url t t 1)))))
      (unwind-protect
          (ignore-errors
            (with-current-buffer buf
              (goto-char (point-min))
              (when (and (eql (bound-and-true-p url-http-response-status) 200)
                         (re-search-forward "\n\r?\n" nil t))
                (seq-filter (lambda (name) (and (stringp name) (> (length name) 0)))
                            (mapcar (lambda (model) (map-elt model 'name))
                                    (map-elt (json-parse-buffer :object-type 'alist :array-type 'list)
                                             'models))))))
        (kill-buffer buf))))

  (defun my/ollama-models ()
    "Models the local Ollama server has pulled, refetched at most every `my/ollama-models-ttl' seconds."
    (if (and my/ollama--models-cache
             (< (float-time (time-since (car my/ollama--models-cache))) my/ollama-models-ttl))
        (cdr my/ollama--models-cache)
      (cdr (setq my/ollama--models-cache (cons (current-time) (my/ollama--fetch-models))))))

  (defun my/ollama--model-limits (model)
    `(,(intern model) (limit (context . ,my/ollama-context-length)
                             (output . ,my/ollama-output-limit))))

  (defun my/ollama--opencode-config (models)
    "opencode config offering only the pulled Ollama MODELS.
Each is sized to Ollama's context so opencode compacts before Ollama truncates
(it otherwise assumes the model's native window). build and plan ask before
edits, shell and fetches; bypass allows everything."
    `((enabled_providers . ["ollama"])
      (model . ,(concat "ollama/" (if (member my/ollama-default-model models)
                                      my/ollama-default-model
                                    (car models))))
      (provider (ollama (models . ,(mapcar #'my/ollama--model-limits models))))
      (permission (edit . "ask") (bash . "ask") (webfetch . "ask"))
      (agent (bypass (mode . "primary")
                     (description . "Build without asking for any permission")
                     (permission (edit . "allow") (bash . "allow") (webfetch . "allow")
                                 (external_directory . "allow") (doom_loop . "allow"))))))

  (defun my/ollama--client (models buffer)
    "An opencode ACP client for BUFFER over the pulled Ollama MODELS."
    (agent-shell--make-acp-client
     :command "${pkgs.opencode}/bin/opencode"
     :command-params '("acp")
     :environment-variables
     (list (concat "OPENCODE_CONFIG_CONTENT="
                   (json-serialize (my/ollama--opencode-config models))))
     :context-buffer buffer))

  (defun my/ollama--mcp-servers-small-enough-for-local-context ()
    (seq-filter (lambda (server) (equal (map-elt server 'name) "emacs-mcp"))
                agent-shell-mcp-servers))

  (defun my/ollama-agent-config (models)
    "An agent-shell config running opencode over the pulled Ollama MODELS."
    (agent-shell-make-agent-config
     :identifier 'ollama
     :mode-line-name "Ollama"
     :buffer-name "Ollama"
     :shell-prompt "Ollama> "
     :shell-prompt-regexp "Ollama> "
     :icon-name "opencode.png"
     :mcp-servers (my/ollama--mcp-servers-small-enough-for-local-context)
     :client-maker (apply-partially #'my/ollama--client models)))

  (defun my/ollama-agent-configs ()
    "`my/ollama--base-agent-configs', then Ollama's when it has pulled a model."
    (append (if (functionp my/ollama--base-agent-configs)
                (funcall my/ollama--base-agent-configs)
              my/ollama--base-agent-configs)
            (when-let* ((models (my/ollama-models)))
              (list (apply-partially #'my/ollama-agent-config models)))))

  (with-eval-after-load 'agent-shell
    (my/guard "ollama-agents"
      (unless (eq agent-shell-agent-configs #'my/ollama-agent-configs)
        (setq my/ollama--base-agent-configs agent-shell-agent-configs
              agent-shell-agent-configs #'my/ollama-agent-configs))))
''
