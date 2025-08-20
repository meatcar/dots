{
  config,
  pkgs,
  specialArgs,
  ...
}:
let
  uPkgs = specialArgs.nixpkgs-unstable;
in
{
  home.packages = [
    (pkgs.writeShellScriptBin "aider" ''
      source ${config.age.secrets.aienv.path}
      ${uPkgs.aider-chat}/bin/aider "$@"
    '')
    (pkgs.writeShellScriptBin "opencode" ''
      source ${config.age.secrets.aienv.path}
      ${uPkgs.opencode}/bin/opencode "$@"
    '')
  ];
  programs.git.ignores = [
    ".aider*"
  ];
}
