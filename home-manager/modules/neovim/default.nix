{
  pkgs,
  config,
  nixpkgs-unstable,
  ...
}:
{
  imports = [
    ../theme
    ../yazi
  ];

  programs.neovim = {
    enable = true;
    withNodeJs = true;
    # Keep legacy defaults (new defaults in stateVersion >= 26.05 are false)
    withRuby = true;
    withPython3 = true;
    # xdg.configFile."nvim" is an outOfStoreSymlink; pass generated plugin
    # init via --cmd instead of writing to ~/.config/nvim/init.lua
    sideloadInitLua = true;

    # NOTE: optional, so only lazy.nvim loads them (its dev.path points at pack/hm/opt)
    plugins = with pkgs.vimPlugins; [
      {
        plugin = sqlite-lua;
        optional = true;
      }
      # TODO: try again. for some reason the bash parser throws errors
      # nvim-treesitter.withAllGrammars
      {
        plugin = pkgs.callPackage (import ./darkman-nvim.nix) { };
        optional = true;
      }
    ];

    extraPackages = with pkgs; [
      luajitPackages.luarocks
      parinfer-rust
      fzf
      trash-cli # nvim-genghis trashCmd

      # for building plugins
      gnumake
      gcc

      # lsps
      copilot-language-server
      nil
      statix
      lua-language-server
      terraform-ls
      gopls
      elixir-ls
      vscode-langservers-extracted # css,eslint,html,json,markdown
      typescript
      typescript-language-server
      bash-language-server
      dockerfile-language-server

      # formatters
      eslint_d
      python3Packages.autopep8
      (pkgs.writeShellScriptBin "gofmt" ''
        ${pkgs.go}/bin/gofmt "$@"
      '')
    ];
  };

  xdg.configFile = {
    nvim.source = config.lib.file.mkOutOfStoreSymlink "${config.me.PRJ_ROOT}/home-manager/modules/neovim/nvim";
    "luacheck/.luacheckrc".text = ''
      globals = {
          "vim",
      }
    '';
  };

  xdg.dataFile =
    let
      # FIXME: init.lua hardcodes the .so names; teach it per-OS and drop this
      soExt = if pkgs.stdenv.hostPlatform.isDarwin then "dylib" else "so";
    in
    {
      "nvim/lib/libparinfer_rust.so".source = "${pkgs.parinfer-rust}/lib/libparinfer_rust.${soExt}";
      # "nvim/lib/nvim-treesitter".source = "${pkgs.vimPlugins.nvim-treesitter.withAllGrammars}";
    };

  home.packages =
    with pkgs;
    [
      nixfmt
      fortune
      shellcheck
      shfmt
      update-nix-fetchgit
      vim-vint
      tree-sitter
      stylua
      cargo
    ]
    ++ [
      nixpkgs-unstable.oxfmt
    ];
}
