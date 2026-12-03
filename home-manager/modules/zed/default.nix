{
  config,
  pkgs,
  lib,
  ...
}:
{
  programs.zed-editor.enable = true;
  # some programs assume zeditor is zed
  home.packages = [
    (pkgs.writeShellScriptBin "zed" ''
      ${lib.getExe config.programs.zed-editor.package} "$@"
    '')
  ]
  ++ (with pkgs; [
    nodejs
    package-version-server
    prettier # default built-in formatter
  ]);
}
