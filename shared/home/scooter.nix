# The Scooter server scooter-mode (wired in emacs/scooter.nix) talks to.
# Set url to "" to keep Scooter out of Emacs and the agent picker.
# local.enable adds scooter-local, which runs one on this machine.
{ config, lib, pkgs, scooter, ... }:

let
  cfg = config.my.scooter;
  gh = cfg.local.github;
  mcpDefaults = {
    SCOOTER_URL = cfg.url;
    SCOOTER_API_URL = cfg.apiUrl;
    SCOOTER_API_KEY_FILE = cfg.mcp.apiKeyFile;
    SCOOTER_DEFAULT_BOARD = cfg.mcp.defaultBoard;
    SCOOTER_HEADERS_COMMAND = "emacsclient --eval '(scooter-auth-headers-json \"home\" {retry})'";
  };
in
{
  options.my.scooter = {
    local.enable = lib.mkEnableOption "scooter-local: Scooter in a k3d cluster on this machine (needs Docker)";
    local.github = {
      enable = lib.mkEnableOption ''
        GitHub in scooter-local sessions: as a GitHub App (privateKeyFile, appId)
        or as one user, from their token (tokenFile, user, email)'';
      privateKeyFile = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "/.+");
        default = null;
        example = "/run/user/1000/secrets/github-app-key.pem";
        description = ''
          App mode: the App's private key (PEM), read by `scooter-local up`, so it
          never enters the Nix store. A sops-nix secret's path works.
        '';
      };
      appId = lib.mkOption {
        type = lib.types.str;
        default = "";
        example = "123456";
        description = "App mode: the GitHub App's ID.";
      };
      installationId = lib.mkOption {
        type = lib.types.str;
        default = "";
        example = "12345678";
        description = "App mode: the installation to mint tokens from. Empty uses the first of owners.";
      };
      owners = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "my-user" "my-org" ];
        description = "App mode: the accounts whose installations the App may use; empty means any.";
      };
      tokenFile = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "/.+");
        default = null;
        example = "/run/user/1000/secrets/github-token";
        description = ''
          Token mode: a file holding a GitHub token (a PAT), read by `scooter-local
          up`. Sessions act as its user.
        '';
      };
      user = lib.mkOption {
        type = lib.types.str;
        default = "";
        example = "Alice";
        description = "Token mode: the name sandbox commits are authored by.";
      };
      email = lib.mkOption {
        type = lib.types.str;
        default = "";
        example = "alice@example.com";
        description = "Token mode: the email sandbox commits are authored by.";
      };
      host = lib.mkOption {
        type = lib.types.str;
        default = "github.com";
        description = "github.com, or a GitHub Enterprise Server hostname.";
      };
    };
    url = lib.mkOption {
      type = lib.types.str;
      default = "https://scooter.dcraw.net";
      example = "https://scooter.example.com";
      description = ''
        Scooter UI origin. Behind oauth2-proxy: scooter-mode reads its
        session cookie (cookieName) from your browser (browser) and keeps
        it in auth-source.
      '';
    };
    browser = lib.mkOption {
      type = lib.types.str;
      default = "any";
      example = "firefox";
      description = ''
        Which browser's session scooter-mode signs in with: "any" reads
        every browser scooter-mode knows (Firefox, Chromium, Chrome,
        Brave, LibreWolf) and opens the sign-in page with the default
        one; a name (firefox, chromium, brave, ...) reads and opens only
        that browser.
      '';
    };
    apiUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://scooter-hooks.dcraw.net/webhooks/agent-api/v1";
      description = ''
        Where a personal API key is accepted (the apikeys contrib's endpoint on
        the webhooks host); scooter-mcp calls it when mcp.apiKeyFile holds a key.
      '';
    };
    mcp.apiKeyFile = lib.mkOption {
      type = lib.types.str;
      default = "${config.xdg.configHome}/scooter/api-key";
      description = ''
        File holding a key from Scooter's Settings → API keys (read and write).
        With it scooter-mcp needs neither Emacs nor a browser session; while
        the file is absent it signs in through scooter-mode.
      '';
    };
    mcp.package = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      description = "scooter-mcp with this module's settings as its defaults; on PATH when url is set.";
      default = pkgs.writeShellApplication {
        name = "scooter-mcp";
        text = ''
          ${lib.concatStrings (lib.mapAttrsToList (name: value: ''
            [ -n "''${${name}+set}" ] || export ${name}=${lib.escapeShellArg value}
          '') mcpDefaults)}
          exec ${pkgs.callPackage ../../pkgs/scooter-mcp { }}/bin/scooter-mcp "$@"
        '';
      };
    };
    mcp.defaultBoard = lib.mkOption {
      type = lib.types.str;
      default = "Scooter";
      description = ''
        Kanban board scooter-mcp's scooter_delegate_task files new cards on
        when the caller names none. Empty starts them unfiled.
      '';
    };
    cookieName = lib.mkOption {
      type = lib.types.str;
      default = "__Host-scooter_oauth2";
      example = "_oauth2_proxy";
      description = ''
        oauth2-proxy's --cookie-name at url (KubeServer
        config/scooter/oauth2-proxy.yaml). scooter-mode looks for this
        cookie in your browser (browser) and sends it.
      '';
    };
  };

  config = lib.mkMerge [
  (lib.mkIf (cfg.url != "") { home.packages = [ cfg.mcp.package ]; })
  # The fork's images: its CI publishes every tag its main renders to its own
  # ghcr, while the default prefix (chadac-me) lacks the ones the fork changed.
  (lib.mkIf cfg.local.enable {
    assertions = lib.optionals gh.enable [
      {
        assertion = (gh.privateKeyFile != null) != (gh.tokenFile != null);
        message = "my.scooter.local.github: set exactly one of privateKeyFile (an App) and tokenFile (a user token)";
      }
      {
        assertion = gh.privateKeyFile != null -> gh.appId != "";
        message = "my.scooter.local.github: an App (privateKeyFile) needs appId";
      }
      {
        assertion = gh.tokenFile != null -> gh.user != "" && gh.email != "";
        message = "my.scooter.local.github: a token (tokenFile) needs user and email for commits";
      }
    ];
    home.packages = [
      (scooter.lib.mkLocal {
        system = pkgs.stdenv.hostPlatform.system;
        module = {
          scooter = {
            registryPrefix = "ghcr.io/dscrawford/scooter/";
            # Hosted's Stop hook (KubeServer): ask with AskUserQuestion, never "should I proceed?".
            agent.hooks.finish-or-ask = {
              event = "Stop";
              command = builtins.readFile ./scooter/finish-or-ask.sh;
            };
            local = { provider = "claude-code"; } // lib.optionalAttrs gh.enable {
              credentials.github = lib.mapAttrs (_: file: { inherit file; })
                (lib.filterAttrs (_: f: f != null) { private-key = gh.privateKeyFile; token = gh.tokenFile; });
            };
          };
          contribs = lib.optionalAttrs gh.enable {
            github = {
              enable = true;
              inherit (gh) host;
              # Nothing reaches this machine from GitHub.
              webhooksEnabled = false;
            } // (if gh.tokenFile != null then {
              tokenSecret = { name = "github"; key = "token"; };
              commitAs = { name = gh.user; email = gh.email; };
            } else {
              inherit (gh) appId installationId owners;
              privateKeySecret = { name = "github"; key = "private-key"; };
            });
          };
        };
      })
    ];
  })
  ];
}
