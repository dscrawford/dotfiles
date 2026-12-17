# shared/emacs/agent-shell.nix
# claude-code-ide and agent-shell elisp, as two ordered pieces that
# emacs.nix assembles in order.
{ pkgs, lib, config, ... }:

let
  # builtins.toJSON on a string yields a quoted, escaped literal that elisp
  # reads correctly — including the JSON overrides value's inner quotes.
  llmEnvAlist = lib.concatMapStringsSep "\n                       "
    (name: ''((name . "${name}") (value . ${builtins.toJSON config.my.llmRouting.env.${name}}))'')
    (builtins.attrNames config.my.llmRouting.env);
  scooterMcp = lib.optionalString (config.my.scooter.url != "") ''
    ((name . "scooter")
                   (command . "${pkgs.callPackage ../../pkgs/scooter-mcp {}}/bin/scooter-mcp")
                   (env . (((name . "SCOOTER_URL") (value . ${builtins.toJSON config.my.scooter.url}))
                           ((name . "SCOOTER_DEFAULT_BOARD") (value . ${builtins.toJSON config.my.scooter.mcp.defaultBoard}))
                           ((name . "SCOOTER_HEADERS_COMMAND")
                            (value . ${builtins.toJSON "emacsclient --eval '(scooter-auth-headers-json \"home\" {retry})'"})))))'';
in
{
  claudeCodeIde =
    ''
      ;; No my/guard: use-package's :catch already demotes errors in its body.
      (use-package claude-code-ide
        :bind ("C-c a" . claude-code-ide-menu)
        :custom
        (claude-code-ide-terminal-backend 'eat)
        :config
        (claude-code-ide-emacs-tools-setup))
    '';

  agentShell =
    ''
      ;; Upstream keeps elicitation forms behind this experimental defvar; set
      ;; before the require so `initialize' advertises elicitation.form, which
      ;; is what makes agents ask questions as an in-buffer form.
      (setq agent-shell-elicitation--experimental-feature-enabled t)
      (my/guard "agent-shell" (require 'agent-shell))
      (global-set-key (kbd "C-c s") 'agent-shell)
      (global-set-key (kbd "C-c S") 'agent-shell-new-shell)
      ;; Type a prompt while the agent is mid-turn: queued when busy, sent
      ;; straight away when idle. Upstream ships it unbound.
      (global-set-key (kbd "C-c q") 'agent-shell-prompt-queue)
      ;; Always prompt for session on start so we can resume from another session
      (setq agent-shell-session-strategy 'prompt)
      ;; Central ~/.emacs.d/agent-shell/<project>/ rather than per-project
      ;; .agent-shell/, so transcripts survive repo cleanups.
      (setq agent-shell-dot-subdir-function
            (lambda (subdir)
              (let ((project (file-name-nondirectory
                              (directory-file-name (agent-shell-cwd)))))
                (expand-file-name
                 (concat "agent-shell/" project "/" subdir "/")
                 user-emacs-directory))))
      (setq agent-shell-anthropic-claude-acp-command
            '("${pkgs.callPackage ../../pkgs/claude-agent-acp {}}/bin/claude-agent-acp"))
      ;; A bare symbol would skip the picker; preselect keeps it, Claude first.
      (setq agent-shell-preferred-agent-config '(preselect . claude-code))
      ;; Only offer agents whose CLI is installed. Building a client is just an
      ;; alist, but it resolves credentials, cheap only under :login auth.
      (setq agent-shell-agent-configs
            (lambda ()
              (seq-filter
               (lambda (maker)
                 (when-let* ((config (ignore-errors (funcall maker)))
                             (client (ignore-errors
                                       (funcall (map-elt config :client-maker)
                                                (current-buffer))))
                             (command (map-elt client :command)))
                   (executable-find command)))
               (agent-shell-default-agent-config-makers))))
      (setq agent-shell-show-context-usage-indicator t)
      ;; Agent sidebar. Deliberately NOT `agent-shell-workspace-toggle', which
      ;; spawns an "Agents" tab and forces buffer isolation -- too much ceremony
      ;; alongside per-project tabs. Bound globally because the package's own
      ;; docs bind via `agent-shell-command-map', which has never existed.
      (my/guard "agent-shell-workspace" (require 'agent-shell-workspace))
      (global-set-key (kbd "C-c TAB") 'agent-shell-workspace-sidebar-toggle)
      ;; The only MCP source for agent-shell sessions: they read neither
      ;; ~/.claude/.mcp.json nor `claude mcp` user scope.
      (setq agent-shell-mcp-servers
            '(((name . "ruflo")
               (command . "ruflo-mcp")
               (args . ()))
              ((name . "emacs-mcp")
               (command . "npx")
               (args . ("-y" "@keegancsmith/emacs-mcp-server")))
              ;; Version pinned so npx serves it from cache rather than
              ;; re-checking the registry on every session start.
              ((name . "web-search")
               (command . "npx")
               (args . ("-y" "open-websearch@1.2.0"))
               (env . (((name . "MODE") (value . "stdio"))
                       ((name . "DEFAULT_SEARCH_ENGINE") (value . "duckduckgo"))
                       ((name . "ALLOWED_SEARCH_ENGINES") (value . "duckduckgo,bing,brave,startpage")))))
              ;; Ollama-backed task offload; routing map comes from
              ;; my.llmRouting (shared/home/llm-routing.nix). Opus stays remote
              ;; — security-scout's pin (2bd9ee8) wants the top-tier model, not
              ;; a local stand-in.
              ((name . "local-llm-router")
               (command . "${pkgs.callPackage ../../pkgs/local-llm-mcp {}}/bin/local-llm-mcp")
               (env . (${llmEnvAlist})))
              ${scooterMcp}))
      ;; acp-shutdown kills only the acp process; TERM its whole group or
      ;; the claude + MCP-server children leak (RUFLO_BUG.md).
      (defun my/acp--kill-group (pgid)
        (signal-process pgid 'KILL))
      (defun my/acp-shutdown--kill-group (&rest args)
        ;; pid bound before negation: a live process can have a nil pid
        ;; (network process), and a :before-advice error aborts acp-shutdown.
        (when-let* ((client (plist-get args :client))
                    (proc (map-elt client :process))
                    ((process-live-p proc))
                    (pid (process-id proc))
                    (pgid (- pid)))
          (signal-process pgid 'TERM)
          (run-at-time 5 nil #'my/acp--kill-group pgid)))
      (with-eval-after-load 'acp
        (advice-add 'acp-shutdown :before #'my/acp-shutdown--kill-group))
      ;; kill-buffer-hook skips live buffers on Emacs exit; sweep here too.
      (defun my/acp--kill-all-groups ()
        (dolist (proc (process-list))
          (when (string-match-p "/claude-agent-acp\\'"
                                (or (car-safe (process-command proc)) ""))
            (when-let* (((process-live-p proc))
                        (pid (process-id proc)))
              (signal-process (- pid) 'TERM)))))
      (add-hook 'kill-emacs-hook #'my/acp--kill-all-groups)
      (defun my/ruflo--reap (proc)
        (when (process-live-p proc)
          (kill-process proc)))
      (defun my/ruflo-register-session ()
        "Register the current agent-shell session with ruflo for coordination."
        (when (executable-find "ruflo")
          (let* ((cwd (agent-shell-cwd))
                 (project (file-name-nondirectory (directory-file-name cwd)))
                 (buf-name (buffer-name))
                 ;; Pipe stdin + EOF: a pty launch never exits (RUFLO_BUG.md).
                 (proc (make-process
                        :name "ruflo-register"
                        :command (list "ruflo" "session" "save"
                                       "-n" (format "agent-shell:%s:%s" project buf-name))
                        :buffer nil
                        :connection-type 'pipe
                        :noquery t
                        :sentinel #'ignore)))
            ;; Errors if the child already exited (e.g. broken ruflo shim);
            ;; must not abort the mode hook.
            (ignore-errors (process-send-eof proc))
            (run-at-time 30 nil #'my/ruflo--reap proc))))
      (add-hook 'agent-shell-mode-hook #'my/ruflo-register-session)
      ;; Copilot ends a turn with a task_complete tool call and puts the
      ;; summary in rawInput, which the collapsed tool block never shows.
      (defun my/agent-shell--surface-task-complete (event)
        (let* ((data (map-elt event :data))
               (tool-call (map-elt data :tool-call))
               (summary (map-nested-elt tool-call '(:raw-input summary))))
          (when (and (equal (map-elt tool-call :title) "task_complete")
                     (stringp summary)
                     (not (string-blank-p summary)))
            (agent-shell--update-fragment
             :state (agent-shell--state)
             :block-id (concat (map-elt data :tool-call-id) "-summary")
             :label-left (propertize "Task complete" 'font-lock-face 'agent-shell-section-heading)
             :body summary
             :expanded t
             :navigation 'never
             :render-body-images t
             :above-last-prompt (not (agent-shell--active-requests-p (agent-shell--state)))))))
      (defun my/agent-shell-subscribe-task-complete ()
        (agent-shell-subscribe-to
         :shell-buffer (current-buffer)
         :event 'tool-call-update
         :on-event #'my/agent-shell--surface-task-complete))
      (add-hook 'agent-shell-mode-hook #'my/agent-shell-subscribe-task-complete)
      ;; Upstream renders every GIF frame but never starts the animation timer.
      ;; Animate only while the image is on screen in a focused frame, so
      ;; background sessions cost nothing.
      (defvar-local my/agent-shell--gif-markers nil)
      (defvar my/agent-shell--gif-sync-timer nil)
      (defun my/agent-shell--gif-visible-p (pos)
        (seq-some (lambda (win)
                    (and (frame-focus-state (window-frame win))
                         (pos-visible-in-window-p pos win)))
                  (get-buffer-window-list (current-buffer) nil 'visible)))
      (defun my/agent-shell--gif-at (pos)
        (let ((img (get-text-property pos 'display)))
          (and (consp img) (eq (car img) 'image)
               (ignore-errors (image-multi-frame-p img))
               img)))
      (defun my/agent-shell--sync-gifs ()
        (setq my/agent-shell--gif-markers
              (seq-filter
               (lambda (m)
                 (when-let* ((img (my/agent-shell--gif-at m)))
                   (let ((timer (image-animate-timer img))
                         (visible (my/agent-shell--gif-visible-p m)))
                     (cond ((and visible (not timer))
                            (image-animate img 0 t (marker-position m)))
                           ((and timer (not visible))
                            (cancel-timer timer))))
                   t))
               my/agent-shell--gif-markers)))
      (defun my/agent-shell--sync-all-gifs ()
        (setq my/agent-shell--gif-sync-timer nil)
        (dolist (buf (buffer-list))
          (with-current-buffer buf
            (when my/agent-shell--gif-markers
              (my/agent-shell--sync-gifs)))))
      (defun my/agent-shell--schedule-gif-sync (&rest _)
        (unless my/agent-shell--gif-sync-timer
          (setq my/agent-shell--gif-sync-timer
                (run-at-time 0 nil #'my/agent-shell--sync-all-gifs))))
      (defun my/agent-shell--collect-gifs (&rest _)
        (let ((pos (point-min)))
          (while (< pos (point-max))
            (when (and (my/agent-shell--gif-at pos)
                       (not (seq-some (lambda (m) (= m pos)) my/agent-shell--gif-markers)))
              (push (copy-marker pos) my/agent-shell--gif-markers))
            (setq pos (next-single-property-change pos 'display nil (point-max)))))
        (when my/agent-shell--gif-markers
          (my/agent-shell--schedule-gif-sync)))
      (defun my/agent-shell--gif-hooks ()
        (add-hook 'window-scroll-functions #'my/agent-shell--schedule-gif-sync nil t))
      (add-hook 'agent-shell-mode-hook #'my/agent-shell--gif-hooks)
      (add-hook 'window-configuration-change-hook #'my/agent-shell--schedule-gif-sync)
      (add-function :after after-focus-change-function #'my/agent-shell--schedule-gif-sync)
      (with-eval-after-load 'agent-shell
        (advice-add 'agent-shell--render-markdown :after #'my/agent-shell--collect-gifs))
      ;; Clipboard image support (not upstream). MIME types are checked first so
      ;; text clipboard falls through to yank. The guard sits INSIDE
      ;; with-eval-after-load so it covers the deferred load too: this body pokes
      ;; at three private upstream functions and is the likeliest thing here to
      ;; break on a bump.
      (with-eval-after-load 'agent-shell
        (my/guard "agent-shell-config"
          ;; C-<tab> conflicts with Emacs.
          (keymap-set agent-shell-mode-map "C-M-<tab>" #'agent-shell-cycle-session-mode)
          (keymap-unset agent-shell-mode-map "C-<tab>")
          ;; Model-switch shim (C-c C-v): claude-agent-acp implements
          ;; session/set_config_option but not session/set_model, and agent-shell
          ;; falls back to the latter when no "model" config option is in session
          ;; state. Current pins do advertise it, so this normally defers upstream.
          (defun my/agent-shell-set-model-via-config-option (orig-fn &rest args)
            (if (agent-shell--config-option-by-category (agent-shell--state) "model")
                (apply orig-fn args)
              (let ((model-id (plist-get args :model-id))
                    (on-success (plist-get args :on-success))
                    (on-failure (plist-get args :on-failure)))
                (agent-shell--set-session-config-option
                 :config-id "model"
                 :value model-id
                 :on-success (lambda ()
                               (map-put! (map-elt (agent-shell--state) :session)
                                         :model-id model-id)
                               (message "Model: %s" model-id)
                               (when on-success (funcall on-success)))
                 ;; Only method-not-found means the agent wants set_model; retry
                 ;; via orig-fn (un-advised, so no loop). Other errors surface.
                 :on-failure (lambda (acp-error raw-message)
                               (cond ((equal -32601 (map-elt acp-error 'code))
                                      (apply orig-fn args))
                                     (on-failure
                                      (funcall on-failure acp-error raw-message))
                                     (t
                                      (message "Failed to change model: %s" acp-error))))))))
          (advice-add 'agent-shell--config-option-set-model-id :around
                      #'my/agent-shell-set-model-via-config-option)
          (when (executable-find "wl-paste")
            (push (list (cons :command "wl-paste")
                        (cons :save (lambda (file-path)
                                      (let ((types (with-temp-buffer
                                                     (call-process "wl-paste" nil t nil "--list-types")
                                                     (buffer-string))))
                                        (unless (string-match-p "image/png" types)
                                          (error "No image in clipboard"))
                                        (let ((exit-code (call-process "wl-paste" nil `(:file ,file-path) nil
                                                                        "-t" "image/png")))
                                          (unless (zerop exit-code)
                                            (error "wl-paste failed with exit code %d" exit-code)))))))
                  agent-shell-clipboard-image-handlers))
          (when (executable-find "pngpaste")
            (push (list (cons :command "pngpaste")
                        (cons :save (lambda (file-path)
                                      (let ((exit-code (call-process "pngpaste" nil nil nil file-path)))
                                        (unless (zerop exit-code)
                                          (error "No image in clipboard (pngpaste exit %d)" exit-code))))))
                  agent-shell-clipboard-image-handlers))))
    '';
}
