{ inputs, ... }:
{
  perSystem =
    {
      pkgs,
      config,
      ...
    }:
    {
      devShells.default = pkgs.mkShell {
        name = "dots";
        inputsFrom = [
          config.treefmt.build.devShell
        ];

        buildInputs = with pkgs; [
          (import inputs.home-manager { inherit pkgs; }).home-manager
          git
          gnupg
          python3
          (pkgs.writeShellScriptBin "agenix" ''
            exec ${pkgs.ragenix}/bin/agenix \
              -i ~/.config/age/id_ed25519 \
              "$@"
          '')
          nil # nix lsp server
          nixd
        ];
        NIX_PATH = builtins.concatStringsSep ":" [
          "nixpkgs=${inputs.nixpkgs}"
          "home-manager=${inputs.home-manager}"
        ];
        NIXOS_CONFIG = ../configuration.nix;
        shellHook = ''
          if [ ! -f crypt/hm-me.nix ]; then
            if which op 2>&1 >/dev/null; then
              echo "WARN: importing secrets from 1password"
              mkdir -p crypt/
              op document get 'crypt dots' --force --out-file crypt/hm-me.nix
            else
              echo "ERROR: `op` command missing, can't import secrets" >&2
            fi
          fi
          if [ ! -f crypt/amp-AGENTS.md ] && which op >/dev/null 2>&1; then
            echo "WARN: importing Amp AGENTS.md from 1password"
            op document get 'amp AGENTS.md' --out-file crypt/amp-AGENTS.md
          fi
        '';
      };
    };
}
