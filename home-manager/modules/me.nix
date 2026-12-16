{
  config,
  lib,
  pkgs,
  ...
}:
{
  options.me = {
    PRJ_ROOT = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/git/hub/meatcar/dots/dots-default";
      description = "Absolute filesystem path to the working copy of this flake (PRJ_ROOT per prj-spec; used by mkOutOfStoreSymlink targets).";
    };

    gitRoot = lib.mkOption {
      type = lib.types.str;
      default = if pkgs.stdenv.hostPlatform.isDarwin then "${config.home.homeDirectory}/git" else "/git";
      defaultText = lib.literalExpression ''if isDarwin then "''${config.home.homeDirectory}/git" else "/git"'';
      description = "Directory that holds the repository checkouts, grouped by forge and owner.";
    };

    identity = {
      name = lib.mkOption {
        type = lib.types.str;
        default = "Denys Pavlov";
        description = "Full name, used as the author identity in git and jj.";
      };
      email = lib.mkOption {
        type = lib.types.str;
        default = "me@denys.me";
        description = "Email address, used as the author identity in git and jj.";
      };
      username = lib.mkOption {
        type = lib.types.str;
        default = "meatcar";
        description = "Forge username, e.g. for jj push bookmark prefixes.";
      };
      jjEmail = lib.mkOption {
        type = lib.types.str;
        default = config.me.identity.email;
        defaultText = lib.literalExpression "config.me.identity.email";
        description = "Author email for jj, when it differs from the git one.";
      };
    };

    signing = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to sign git commits and jj pushes.";
      };
      key = lib.mkOption {
        type = lib.types.str;
        default = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQCmjSaKhGA2u53U8Uq+wtxjZO+Pu6eryo4D5Ld5dR8H9jxqogtA8mLnqdttOKQy8XITxehdh2IUC8JIxtBBT+KpoUjld+rU1HUHJK1c+WXyiZoEdIlZu4DTHjINasqeqNPKzZAF9iDQZR1hGjL0RRRk1Dnwr0CEa4EfDhOgXGHRcAXMihepPRfcQl1+p9UzOeUqs9oF96yLdZgjon/Rf6nFf0uaIVk7oJQfQ63CtydgwY9Ja3gm8y5mZ/gLFkzUu6yX5b+b3gUg/FCFINK9vSVMrVy9t/ITAedZ2b9y/Wef0+SlJ68dLVvcoxjX0uWEwwdDs5XezjdoFIGyDz4TYbKVtYq5D09O+QSVCxk6vorW0AV9igi9YEBA2+rc7oC0srdkb4sfjw7mCG+sDTYmrKmu5nqq+BNaixU8yvUK3liDlXr6mN+dV9O/Ekg/KRyulY9DCRD7MGA6BPX71O3xX04diKEe8U/clYgsZdrWJfUBD5I96VyVzs6wOOQwYzLOk8k0U1+mM/CqBt9x2t+6x/hkoXkNQ2FlInjlUcjy0YPlP+u5gvxiVD2GxCHgnviUTq7IuUGTJgTMIq6FEfPTEmaVtjSGIKF0SbLryRHwyTkIFWj+U3tRACDgwANQNAnwYVmnizv6Y/YlnoYdGwvWf/5qKqbXmVZxycSpxwgsuqhrBQ==";
        description = "SSH public key used to sign git commits and jj pushes.";
      };
      retiredKeys = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBcq01gh2tn/+hcm75N3LnS003mUBjXcT6qNndMhObPO"
        ];
        description = "Former signing keys, still trusted so older commits verify.";
      };
    };
  };

  config = {
    programs.git.settings.user = {
      name = config.me.identity.name;
      email = config.me.identity.email;
    };
    programs.jujutsu.settings.user = {
      name = config.me.identity.name;
      email = config.me.identity.jjEmail;
    };
  };
}
