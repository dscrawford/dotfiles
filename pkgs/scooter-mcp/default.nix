{ lib, writeShellApplication, nodejs }:

let
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.fileFilter (f: f.hasExt "mjs") ./.;
  };
in
writeShellApplication {
  name = "scooter-mcp";
  runtimeInputs = [ nodejs ];
  text = ''
    exec node ${src}/server.mjs "$@"
  '';
}
