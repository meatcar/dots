{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  gitmessage = pkgs.writeText "gitmessage" ''

    # type(scope): applying this commit will...
    # type: build ci chore docs feat fix perf refactor revert style test
    # !: breaking change
    #
    # What, Why, not how.
    #'';
  alipesEmail = "denysp@alipes.com";
  # NOTE: watson also mounts gitRoot at ~/git, and gitdir: does not see through mounts.
  alipesDirs = lib.unique [
    "${config.me.gitRoot}/hub/alipes"
    "${config.home.homeDirectory}/git/hub/alipes"
  ];
  signerEmails = lib.unique [
    config.me.identity.email
    config.me.identity.jjEmail
    alipesEmail
  ];
  allowedSigners = pkgs.writeText "allowed_signers" (
    lib.concatMapStrings (key: ''
      ${lib.concatStringsSep "," signerEmails} namespaces="git" ${key}
    '') ([ config.me.signing.key ] ++ config.me.signing.retiredKeys)
  );
  prePushSigned = pkgs.writeShellApplication {
    name = "git-pre-push-signed";
    runtimeInputs = with pkgs; [
      coreutils
      gnused
    ];
    text = builtins.readFile ./pre-push-signed.sh;
  };
in
{
  imports = [
    ../me.nix
    ../1password/packages.nix
    ../mr
    ./repos
    ./lazygit.nix
  ];

  programs.git = {
    enable = true;
    package = pkgs.gitFull;
    lfs.enable = true;
    settings = {
      user.signingKey = config.me.signing.key;
      commit.template = "${gitmessage}";
      worktree.useRelativePaths = true;

      gpg = {
        format = "ssh";
        ssh = {
          # FIXME: hardcoded app path; check pkgs._1password-gui darwin support later
          program =
            if pkgs.stdenv.hostPlatform.isDarwin then
              "/Applications/1Password.app/Contents/MacOS/op-ssh-sign"
            else
              lib.getExe' config.programs._1password-gui.package "op-ssh-sign";
          allowedSignersFile = "${allowedSigners}";
        };
      };
      commit = {
        gpgsign = config.me.signing.enable;
      };
      hook.require-signed = lib.mkIf config.me.signing.enable {
        event = "pre-push";
        command = lib.getExe prePushSigned;
      };
    };
    includes = [
      { path = ./config; }
      { path = "${inputs.catppuccin-delta}/catppuccin.gitconfig"; }
    ]
    ++ lib.concatMap (dir: [
      {
        condition = "gitdir:${dir}/**";
        contents = {
          user.email = alipesEmail;
        };
      }
      {
        condition = "gitdir:${dir}/**";
        path = "${dir}/.gitconfig";
      }
    ]) alipesDirs;
    attributes = [
      "*.c     diff=cpp"
      "*.h     diff=cpp"
      "*.c++   diff=cpp"
      "*.h++   diff=cpp"
      "*.cpp   diff=cpp"
      "*.hpp   diff=cpp"
      "*.cc    diff=cpp"
      "*.hh    diff=cpp"
      "*.cs    diff=csharp"
      "*.css   diff=css"
      "*.html  diff=html"
      "*.xhtml diff=html"
      "*.ex    diff=elixir"
      "*.exs   diff=elixir"
      "*.go    diff=golang"
      "*.php   diff=php"
      "*.pl    diff=perl"
      "*.py    diff=python"
      "*.md    diff=markdown"
      "*.rb    diff=ruby"
      "*.rake  diff=ruby"
      "*.rs    diff=rust"
      "*.java  diff=java"
      "*.m     diff=objc"
      "*.mm    diff=objc"
    ];
  };

  home.packages = with pkgs; [
    glab # gitlab CLI
    git-absorb # quick fixup rebases
    lab # gitlab cli
    hub # github cli (pre-gh, less official)
    gibo # .gitignore boilerplate from github/gitignore
    # gitu # cli magit
  ];

  xdg.configFile."gitu/config.toml".source = ./gitu-config.toml;

  programs.gh = {
    enable = true;
    settings = {
      git_protocol = "ssh";
    };
  };

  programs.delta = {
    enable = true;
    options = {
      navigate = true;
      light = {
        light = true;
        features = "catppuccin-latte";
      };
      dark = {
        light = false;
        features = "catppuccin-mocha";
      };
    };
  };

  programs.fish.shellInit = ''
    set -x DELTA_FEATURES "+$(get-theme)"
  '';
}
