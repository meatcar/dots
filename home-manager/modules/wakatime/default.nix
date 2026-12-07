{ pkgs, ... }:
{
  home.packages = with pkgs; [
    wakatime
    (writeShellScriptBin "wakatime-wrapper" ''
      ${wakatime}/bin/wakatime-cli "$@"
    '')
  ];

  programs.fish.plugins = [
    {
      name = "wakatime";
      src = pkgs.fishPlugins.wakatime-fish;
    }
  ];
}
