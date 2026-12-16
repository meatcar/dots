{
  runCommand,
  t3-sync-amp-acp,
  amp-acp,
  nodejs,
  shellcheck,
  gnutar,
}:
runCommand "t3-sync-amp-acp-check"
  {
    nativeBuildInputs = [
      t3-sync-amp-acp
      nodejs
      shellcheck
      gnutar
    ];
  }
  ''
    shellcheck -s sh ${./t3-sync-amp-acp.sh} ${./remote-install.sh} ${./amp-acp.sh}

    tmp=$(mktemp -d)
    export HOME="$tmp/home"
    mkdir -p "$HOME/.t3/userdata"

    # --if-configured skips when settings.json does not exist
    t3-sync-amp-acp --local --if-configured --command amp-acp
    t3-sync-amp-acp --local --if-configured
    test ! -e "$HOME/.local"
    test ! -e "$HOME/.t3/userdata/settings.json"

    # Existing settings without acpRegistry_amp are untouched under --if-configured
    printf '{"favorites":[{"provider":"antigravity","model":"gemini-4-neon"}]}\n' > "$HOME/.t3/userdata/settings.json"
    t3-sync-amp-acp --local --if-configured --command amp-acp
    node -e '
      const fs = require("node:fs");
      const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
      if (s.providerInstances) process.exit(1);
    ' "$HOME/.t3/userdata/settings.json"

    # Default --local creates acpRegistry_amp when missing and preserves existing keys
    t3-sync-amp-acp --local --command amp-acp
    node -e '
      const fs = require("node:fs");
      const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
      if (s.favorites?.[0]?.provider !== "antigravity") process.exit(1);
      if (s.providerInstances?.acpRegistry_amp?.config?.commandPath !== "amp-acp") process.exit(1);
    ' "$HOME/.t3/userdata/settings.json"

    # Idempotent re-run succeeds
    t3-sync-amp-acp --local --if-configured --command amp-acp

    # --revert removes commandPath while keeping the provider entry
    t3-sync-amp-acp --local --revert
    node -e '
      const fs = require("node:fs");
      const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
      if ("commandPath" in (s.providerInstances?.acpRegistry_amp?.config ?? {})) process.exit(1);
      if (s.providerInstances?.acpRegistry_amp?.config?.agentId !== "amp-acp") process.exit(1);
    ' "$HOME/.t3/userdata/settings.json"

    # Stale local shim (without ~/.local/lib/amp-acp/index.js) is refreshed when no other amp-acp is on PATH
    mkdir -p "$HOME/.local/bin"
    install -m755 ${./amp-acp.sh} "$HOME/.local/bin/amp-acp"
    PATH="$HOME/.local/bin:$PATH" t3-sync-amp-acp --local
    test -f "$HOME/.local/lib/amp-acp/index.js"
    node -e '
      const fs = require("node:fs");
      const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
      const expected = process.argv[2] + "/.local/bin/amp-acp";
      if (s.providerInstances?.acpRegistry_amp?.config?.commandPath !== expected) process.exit(1);
    ' "$HOME/.t3/userdata/settings.json" "$HOME"

    # When a non-shim amp-acp exists later on PATH, --local removes the shadowing shim and points to it
    nix_bin="$tmp/nix-profile/bin"
    mkdir -p "$nix_bin"
    printf '#!/bin/sh\nexit 0\n' > "$nix_bin/amp-acp"
    chmod 755 "$nix_bin/amp-acp"
    PATH="$HOME/.local/bin:$nix_bin:$PATH" t3-sync-amp-acp --local
    test ! -e "$HOME/.local/bin/amp-acp"
    test ! -e "$HOME/.local/lib/amp-acp/index.js"
    node -e '
      const fs = require("node:fs");
      const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
      if (s.providerInstances?.acpRegistry_amp?.config?.commandPath !== process.argv[2]) process.exit(1);
    ' "$HOME/.t3/userdata/settings.json" "$nix_bin/amp-acp"

    # Explicit --command also removes any stale local shim
    install -m755 ${./amp-acp.sh} "$HOME/.local/bin/amp-acp"
    t3-sync-amp-acp --local --t3-dir "$tmp/missing" --if-configured --command "$nix_bin/amp-acp"
    test -x "$HOME/.local/bin/amp-acp"
    t3-sync-amp-acp --local --if-configured --command "$nix_bin/amp-acp"
    test ! -e "$HOME/.local/bin/amp-acp"

    # Exercise remote-install.sh payload flow end-to-end
    rhome="$tmp/remote-home"
    payload="$tmp/payload"
    mkdir -p "$rhome" "$payload"
    cp ${amp-acp}/share/amp-acp/index.js "$payload/index.js"
    cp ${./patch-t3-settings.mjs} "$payload/patch-t3-settings.mjs"
    cp ${./remote-install.sh} "$payload/remote-install.sh"
    cp ${./amp-acp.sh} "$payload/amp-acp.sh"

    # A skipped sync must not install anything, even with a default command.
    printf '{"ifConfigured":true}\n' > "$payload/options.json"
    HOME="$rhome" sh "$payload/remote-install.sh" "$payload"
    test ! -e "$rhome/.local"
    mkdir -p "$rhome/.t3/userdata" "$rhome/.local/bin"
    echo '{}' > "$rhome/.t3/userdata/settings.json"
    install -m755 "$nix_bin/amp-acp" "$rhome/.local/bin/amp-acp"
    HOME="$rhome" sh "$payload/remote-install.sh" "$payload"
    cmp "$nix_bin/amp-acp" "$rhome/.local/bin/amp-acp"
    test ! -e "$rhome/.local/lib"

    # Explicit commands configure T3 without installing a shadowing shim.
    printf '{"commandPath":"/opt/bin/amp-acp"}\n' > "$payload/options.json"
    HOME="$rhome" sh "$payload/remote-install.sh" "$payload"
    grep -qF '/opt/bin/amp-acp' "$rhome/.t3/userdata/settings.json"
    cmp "$nix_bin/amp-acp" "$rhome/.local/bin/amp-acp"
    test ! -e "$rhome/.local/lib"

    # A real install must refuse both foreign binaries and dangling symlinks.
    printf '{"t3Dir":"","commandPath":"","ifConfigured":false,"revert":false}\n' > "$payload/options.json"
    cp "$rhome/.t3/userdata/settings.json" "$tmp/before"
    check_refusal() {
      if HOME="$rhome" sh "$payload/remote-install.sh" "$payload" 2>"$tmp/error"; then
        echo "unexpectedly replaced an unmanaged amp-acp" >&2
        exit 1
      fi
      grep -qF "refusing to replace" "$tmp/error"
      cmp "$tmp/before" "$rhome/.t3/userdata/settings.json"
      test ! -e "$rhome/.local/lib"
    }
    check_refusal
    cmp "$nix_bin/amp-acp" "$rhome/.local/bin/amp-acp"
    rm "$rhome/.local/bin/amp-acp"
    ln -s "$tmp/missing" "$rhome/.local/bin/amp-acp"
    check_refusal
    test -L "$rhome/.local/bin/amp-acp"
    rm "$rhome/.local/bin/amp-acp"

    HOME="$rhome" sh "$payload/remote-install.sh" "$payload"
    test -x "$rhome/.local/bin/amp-acp"
    test -f "$rhome/.local/lib/amp-acp/index.js"
    node --check "$rhome/.local/lib/amp-acp/index.js"
    node -e '
      const fs = require("node:fs");
      const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
      const expected = process.argv[2] + "/.local/bin/amp-acp";
      if (s.providerInstances?.acpRegistry_amp?.config?.commandPath !== expected) process.exit(1);
    ' "$rhome/.t3/userdata/settings.json" "$rhome"

    # Updating an existing install still refreshes the bundle.
    echo stale > "$rhome/.local/lib/amp-acp/index.js"
    HOME="$rhome" sh "$payload/remote-install.sh" "$payload"
    cmp "$payload/index.js" "$rhome/.local/lib/amp-acp/index.js"

    touch "$out"
  ''
