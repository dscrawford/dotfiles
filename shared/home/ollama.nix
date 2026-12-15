# shared/home/ollama.nix
# Renders as a systemd user service on Linux, launchd agent on macOS (Metal
# needs no flag); backs local-llm-router. Desktop overrides package in flake.nix.
{ config, lib, pkgs, ... }:

let
  cfg = config.my.ollama;
  ollama = config.services.ollama;
  pullModels = pkgs.writeShellApplication {
    name = "ollama-pull-models";
    runtimeInputs = [ ollama.package ];
    runtimeEnv.OLLAMA_HOST = "${ollama.host}:${toString ollama.port}";
    text = ''
      for _ in $(seq 60); do
        ollama list >/dev/null 2>&1 && break
        sleep 1
      done
      ${lib.concatMapStringsSep "\n" (model: "ollama pull ${lib.escapeShellArg model}") cfg.models}
    '';
  };
in
{
  options.my.ollama.models = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    example = [ "gemma4:12b" ];
    description = ''
      Models pulled at login, so they appear in agent-shell's Ollama model picker.
      Empty by default: each is gigabytes, and most hosts have no GPU for them.
    '';
  };

  options.my.ollama.defaultModel = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    example = "gemma4:12b";
    description = "Model agent-shell's Ollama sessions start on; null means the first pulled.";
  };

  config = {
    services.ollama = {
      enable = lib.mkDefault true;
      # Explicit loopback pin so an upstream default change can't widen the
      # unauthenticated API beyond localhost.
      host = "127.0.0.1";
      port = 11434;
      # The 4096-token default on <24 GiB GPUs is too small for opencode; q8_0 KV
      # cache needs flash attention.
      environmentVariables = {
        OLLAMA_CONTEXT_LENGTH = "32768";
        OLLAMA_FLASH_ATTENTION = "1";
        OLLAMA_KV_CACHE_TYPE = "q8_0";
        OLLAMA_NUM_PARALLEL = "1";
        OLLAMA_MAX_LOADED_MODELS = "1";
      };
    };

    systemd.user.services.ollama-models = lib.mkIf (pkgs.stdenv.hostPlatform.isLinux && cfg.models != [ ]) {
      Unit = {
        Description = "Pull the Ollama models in my.ollama.models";
        After = [ "ollama.service" ];
        Requires = [ "ollama.service" ];
      };
      Service = {
        Type = "oneshot";
        ExecStart = lib.getExe pullModels;
      };
      Install.WantedBy = [ "default.target" ];
    };

    launchd.agents.ollama-models = lib.mkIf (pkgs.stdenv.hostPlatform.isDarwin && cfg.models != [ ]) {
      enable = true;
      config = {
        ProgramArguments = [ (lib.getExe pullModels) ];
        RunAtLoad = true;
      };
    };
  };
}
