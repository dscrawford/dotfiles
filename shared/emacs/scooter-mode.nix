# shared/emacs/scooter-mode.nix
# scooter-mode (github.com/chadac-me/scooter-mode), the Emacs package, and the
# `scooter` bridge it drives (`scooter acp`, an ACP agent for agent-shell),
# which upstream moved to github.com/chadac-me/scooter-cli.
#
# Both are pinned to the dscrawford forks, synced with Scooter main 2469e13
# (v1.6.0 + #1600, #1601). scooter-mode's sync/upstream-main is upstream main
# plus the fork's Emacs work: kanban boards with gates, browser sign-in,
# folders and retention, roles, API keys, linked accounts, MCP servers,
# grants, the session view, approval cards and permission asks, one-shots,
# the model picker, link labels and PR states, diagrams, waiting runs,
# versions. scooter-cli's feat/scooter-mode-bridge adds what that Emacs side
# needs: session list and resume, the model picker, images, pushes and
# steering, approval and permission cards, run status. Move back to chadac-me
# once those merge.
{ pkgs }:

let
  version = "0.1.0-unstable-2026-12-16";
  src = pkgs.fetchFromGitHub {
    owner = "dscrawford";
    repo = "scooter-mode";
    rev = "0f9e20a1fc512c3be4178445972911fd37e5e0e6";
    hash = "sha256-35trOK5m+jc/EiEY/grBkD5eZ+DeR5d5z0wXlcvjbYI=";
  };
  bridgeSrc = pkgs.fetchFromGitHub {
    owner = "dscrawford";
    repo = "scooter-cli";
    rev = "8dde416bc672ec61767a82f93a61707eed5e7982";
    hash = "sha256-+UZYrbK4oWp+9NP0FZ/WRW1q19PWSMWJ29EQ/4Z8nzI=";
  };
in
{
  inherit src version;

  bridge = pkgs.buildGoModule {
    pname = "scooter";
    inherit version;
    src = bridgeSrc;
    subPackages = [ "cmd/scooter" ];
    vendorHash = null;
    ldflags = [ "-s" "-w" "-X main.version=${version}" ];
    meta.mainProgram = "scooter";
  };

  # agent-shell comes from custom-packages.nix, so the package compiles
  # against the agent-shell it runs with.
  elisp = { epkgs, agent-shell }: epkgs.trivialBuild {
    pname = "scooter";
    inherit version;
    src = "${src}/lisp";
    packageRequires = [ epkgs.magit-section epkgs.transient agent-shell ];
  };
}
