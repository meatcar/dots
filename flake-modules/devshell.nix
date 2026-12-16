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
          go-task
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
          [ -e private ] || echo "WARN: private/ missing; run: task setup" >&2
        '';
      };
    };
}
