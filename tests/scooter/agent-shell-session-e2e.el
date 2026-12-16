;;; agent-shell-session-e2e.el --- scooter-session and scooter-about -*- lexical-binding: t -*-

(defun e2e-session ()
  (let ((old (e2e-old-buffer)))
    (unless (eq (lookup-key (current-global-map) (kbd "C-c J i")) #'scooter-session)
      (error "C-c J i is not scooter-session"))
    (with-current-buffer old
      (unless (eq (key-binding (kbd "C-c C-i")) #'scooter-session) (error "C-c C-i is not scooter-session in a shell"))
      (save-window-excursion (call-interactively #'scooter-session)))
    (let ((buf (get-buffer "*scooter-session: fix-the-login-redirect*")))
      (unless buf (error "No session buffer: %S" (mapcar #'buffer-name (buffer-list))))
      (dolist (s '("Fix the login redirect" "Vite dev" "#7"))
        (unless (e2e-has buf s) (error "Session view lacks %S:\n%s" s (e2e-text buf))))
      (kill-buffer buf))))

(defun e2e-about ()
  (unless (eq (lookup-key (current-global-map) (kbd "C-c J v")) #'scooter-about)
    (error "C-c J v is not scooter-about"))
  (save-window-excursion (call-interactively #'scooter-about))
  (let ((buf (get-buffer "*scooter-about*")))
    (e2e-wait (lambda () (e2e-has buf "v1.6.0")) "the server's release")
    (dolist (re '("synced against Scooter 1\\.6\\.0, main 2469e13"
                  "^  bridge        0\\.1\\.0-unstable-"
                  "^  home +v1\\.6\\.0"))
      (unless (string-match-p re (e2e-text buf)) (error "About lacks %S:\n%s" re (e2e-text buf))))
    (kill-buffer buf)))
