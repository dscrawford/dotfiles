# shared/emacs/scooter-mode.nix
# scooter-mode (github.com/chadac-me/scooter-mode), the Emacs package, and the
# `scooter` bridge it drives (`scooter acp`, an ACP agent for agent-shell),
# which upstream moved to github.com/chadac-me/scooter-cli.
#
# Both are pinned to the dscrawford forks. scooter-mode's sync/upstream-main is
# upstream main plus the fork's Emacs work (kanban boards, browser sign-in,
# folders, roles, API keys, grants, approval cards, one-shots, versions).
# scooter-cli's feat/scooter-mode-bridge adds what that Emacs side needs:
# session list and resume, the model picker, images, pushes and steering,
# approval cards. Move back to chadac-me once those merge.
{ pkgs }:

let
  version = "0.1.0-unstable-2026-12-15";
  src = pkgs.fetchFromGitHub {
    owner = "dscrawford";
    repo = "scooter-mode";
    rev = "030118029de858a174957968035eec8fbeb378e9";
    hash = "sha256-j9iFT9mzW/Da8OHZuwL1Vs5hmtXLWagd1xVafOqRKwU=";
  };
  bridgeSrc = pkgs.fetchFromGitHub {
    owner = "dscrawford";
    repo = "scooter-cli";
    rev = "9d1861a33f2d7c48a25bf76c89ad09d8733e22bd";
    hash = "sha256-8lm/UXBzHDsLWB+H442Sso4OYUMDht6AxwzB/ipf2SM=";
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
