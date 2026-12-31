{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  # TODO: drop once oyui flake adds oniguruma to buildInputs (cargoSetupHook forces system libonig).
  # see https://github.com/NixOS/nixpkgs/commit/44cddf92c432
  oyui = inputs.oyui.packages.${pkgs.stdenv.hostPlatform.system}.oyui.overrideAttrs (old: {
    buildInputs = (old.buildInputs or [ ]) ++ [ pkgs.oniguruma ];
  });
in
{
  imports = [
    ../me.nix
    ./jjui.nix
  ];
  home.packages =
    (with pkgs; [
      lazyjj
      watchman
      meld
    ])
    ++ [ oyui ];
  programs.jujutsu =
    let
      delta = "${lib.getExe config.programs.delta.package}";
      deltaArgs = [
        # trim file paths to just the filename relative to the repo
        "--file-transformation"
        "s;^.*/jj-diff-[^/]*/[^/]*/;;"
      ];

    in
    {
      enable = true;
      package = lib.mkDefault pkgs.jujutsu;
      settings = {
        signing = {
          behavior = "drop";
          backend = "ssh";
          key = config.programs.git.settings.user.signingKey;
          backends.ssh = {
            program = config.programs.git.settings.gpg.ssh.program;
            allowed-signers = config.programs.git.settings.gpg.ssh.allowedSignersFile;
          };
        };
        # NOTE: jj 0.47 defaults this to none(); "~signed() & mine()" is what git.sign-on-push = true migrated to.
        revsets.git-sign-on-push = lib.mkIf config.me.signing.enable "~signed() & mine()";
        # Settings from https://oppi.li/posts/configuring_jujutsu/
        template-aliases = {
          "format_timestamp(timestamp)" = "timestamp.ago()";
          "format_short_id(id)" = "id.shortest(4)";
        };
        templates = {
          git_push_bookmark = ''
            "${config.me.identity.username}/push-" ++ change_id.short()
          '';
          log_node = ''
            label("node",
              coalesce(
                if(!self, label("elided", "~")),
                if(current_working_copy, label("working_copy", "@")),
                if(conflict, label("conflict", "×")),
                if(immutable, label("immutable", "◆")),
                label("normal", "○")
              )
            )
          '';
          draft_commit_description = ''
            concat(
              "JJ: A short and descriptive commit message following conventional commits:\n",
              "JJ: Format: <type>(<scope>): <description>\n",
              "JJ: Types: feat, fix, docs, style, refactor, perf, test, chore, revert, build, ci\n",
              "JJ: Scope: optional, kebab-case, nested with /, e.g. (auth), (api/token)\n",
              coalesce(description, default_commit_description, "\n"),
              "\n",
              surround(
                "\nJJ: This commit contains the following changes:\n", "",
                indent("JJ:     ", diff.stat(72)),
              ),
              "\nJJ: ignore-rest\n",
              diff.git(),
            )
          '';
          new_commit_description = ''
            if(parents.len() > 1,
              "Merge " ++ parents.skip(1).map(|p| if(
                p.bookmarks(),
                p.bookmarks().first().name(),
                p.change_id().shortest(8)
              )).join(", ") ++ " into " ++ if(
                parents.first().bookmarks(),
                parents.first().bookmarks().first().name(),
                parents.first().change_id().shortest(8)
              ) ++ "\n",
              ""
            )
          '';
          short_log = ''
            if(root,
              format_root_commit(self),
              label(if(current_working_copy, "working_copy"),
                concat(
                  separate(" ",
                    format_short_change_id_with_hidden_and_divergent_info(self),
                    format_short_commit_id(commit_id),
                    if(empty, label("empty", "(empty)")),
                    if(description,
                      description.first_line(),
                      label(if(empty, "empty"), description_placeholder),
                    ),
                    bookmarks,
                    tags,
                    working_copies,
                    if(git_head, label("git_head", "HEAD")),
                    if(conflict, label("conflict", "conflict")),
                    if(config("ui.show-cryptographic-signatures").as_boolean(),
                      format_short_cryptographic_signature(signature)),
                  ) ++ "\n",
                ),
              )
            )
          '';
          workspace_list = ''
            label(if(current_workspace, "current_workspace"),
              concat(
                name,
                if(current_workspace, " (current)"),
                ": ",
                separate("  ",
                  if(root, label("path", root.absolute())),
                  format_commit_summary_with_refs(
                    target,
                    format_commit_ref_names(target.bookmarks()),
                  ),
                ),
                "\n",
              )
            )
          '';
        };
        aliases = {
          # source: https://github.com/jj-vcs/jj/discussions/5568#discussioncomment-13034102
          tug = [
            "util"
            "exec"
            "--"
            "sh"
            "-c"
            ''
              if [ -z "$1" ]; then
                jj bookmark move --from "closest_bookmark(@)" --to "closest_pushable(@)"
              else
                jj bookmark move --to "closest_pushable(@)" "$@"
              fi
            ''
            ""
          ];
          l = [
            "log"
            "-Tbuiltin_log_oneline"
          ];

          # source: https://isaaccorbrey.com/notes/jujutsu-megamerges-for-fun-and-profit
          # `jj stack <revset>` to include specific revs
          stack = [
            "rebase"
            "--after"
            "trunk()"
            "--before"
            "closest_merge(@)"
            "--revisions"
          ];
          # `jj stage` to include the whole stack after the megamerge
          stage = [
            "stack"
            "closest_merge(@)+:: ~ empty()"
          ];

          # source: https://github.com/thoughtpolice/a/blob/2f768e1b0407bc63d6dd01097ff1c5210e48d8f6/tilde/aseipp/dotfiles/jj/config.toml#L98-L104
          # via: https://isaaccorbrey.com/notes/jujutsu-megamerges-for-fun-and-profit
          restack = [
            "rebase"
            "--onto"
            "trunk()"
            "--source"
            "roots(trunk()..) & stack()"
            "--simplify-parents"
          ];
        };
        revset-aliases = {
          # NOTE: coalesce = first present wins, unlike default latest()
          "trunk()" =
            let
              names = [
                "dev"
                "develop"
                "stg"
                "staging"
                "main"
                "master"
              ];
              remotes = [
                "origin"
                "upstream"
              ];
              candidates = lib.concatMap (
                name: map (remote: ''remote_bookmarks(exact:"${name}", exact:"${remote}")'') remotes
              ) names;
            in
            "coalesce(${lib.concatStringsSep ", " (candidates ++ [ "root()" ])})";
          # Last Common Commit
          "closest_bookmark(to)" = "heads(::to & bookmarks())";
          "closest_pushable(to)" = "heads(::to & mutable() & ~description(exact:'') & (~empty() | merges()))";
          # jjflow
          "unmerged()" = "bookmarks() & ~::dev()";
          "unpublished()" = "bookmarks() & ~::trunk()";
          "private()" = "description(regex:'^(wip|private)') | bookmarks(regex:'^(wip|private)/')";
          # NOTE: description('') is a glob, so it matches only undescribed commits
          "work()" = "heads(::@ & (description('') | private())) & ~bookmarks()";

          # source: https://isaaccorbrey.com/notes/jujutsu-megamerges-for-fun-and-profit
          "closest_merge(to)" = "heads(::to & merges())";

          # source: https://github.com/thoughtpolice/a/blob/2f768e1b0407bc63d6dd01097ff1c5210e48d8f6/tilde/aseipp/dotfiles/jj/config.toml#L98-L104
          # via: https://isaaccorbrey.com/notes/jujutsu-megamerges-for-fun-and-profit
          "stack()" = "stack(@)";
          "stack(x)" = "stack(x, 2)";
          "stack(x, n)" = "ancestors(reachable(x, mutable()), n)";
        };

        # use watchman to auto-snapshot, no need to re-run jj
        # source: https://github.com/yum0e/kekkai?tab=readme-ov-file#watchman-setup
        fsmonitor.backend = "watchman";
        fsmonitor.watchman.register-snapshot-trigger = true;
        snapshot.auto-update-stale = true;

        git = {
          colocate = true;
          write-change-id-header = true;
          fetch = [ "glob:*" ];
          private-commits = "private()";
        };
        remotes.origin.auto-track-bookmarks = "*";
        fix.tools = {
          "50_treefmt" = {
            command = [
              "treefmt"
              "--no-cache"
              "--stdin"
              "$path"
            ];
            patterns = [ "glob:'**/*'" ];
          };
        };
        merge.hunk-level = "word";
        merge-tools =
          let
            # source: https://github.com/jj-vcs/jj/wiki/Vim,-Neovim#using-neovim-as-a-diff-editor-with-existing-git-tooling
            nativeWrapper = tool: rec {
              program = "sh";
              edit-args = [
                "-c"
                ''
                  set -eu
                  export NO_AGENT_TRAILERS=1
                  rm -f "$right/JJ-INSTRUCTIONS"
                  git -C "$left" init -q
                  git -C "$left" add -A
                  git -C "$left" commit -q -m baseline --allow-empty # create parent commit
                  mv "$left/.git" "$right"
                  git -C "$right" add --intent-to-add -A # create current working copy
                  (cd "$right"; ${tool})
                  git -C "$right" diff-index --quiet --cached HEAD && { echo "No changes done, aborting split."; exit 1; }
                  git -C "$right" commit -q -m split # create commit on top of parent including changes
                  git -C "$right" restore . # undo changes in modified files
                  git -C "$right" reset .   # undo --intent-to-add
                  git -C "$right" clean -q -df # remove untracked files
                ''
              ];
            };
          in
          {
            weave = {
              program = "${lib.getExe' pkgs.weave "weave-driver"}";
              merge-args = [
                "$base"
                "$left"
                "$right"
                "-o"
                "$output"
                "-l"
                "$marker_length"
                "-p"
                "$path"
              ];
              merge-conflict-exit-codes = [ 1 ];
              merge-tool-edits-conflict-markers = true;
              conflict-marker-style = "git";
            };
            nvim = nativeWrapper "nvim";
            nvim-neogit = nativeWrapper ''nvim -c "lua require('lazy').load({plugins = {'neogit'}})" -c Neogit'';
            lazygit = nativeWrapper "lazygit --screen-mode half";
            gitu = nativeWrapper "gitu";
            oyui = {
              program = lib.getExe' oyui "oyui";
              edit-args = [
                "diff"
                "$left"
                "$right"
              ];
            };
            delta = {
              program = delta;
              diff-expected-exit-codes = [
                0
                1
              ];
              diff-args = deltaArgs ++ [
                "$left"
                "$right"
              ];
            };
          };
        ui = {
          default-command = "status";
          editor = [
            "nvim"
            "+$line"
          ];
          merge-editor = "weave";
          diff-editor = "oyui";
          diff-instructions = false;
          # hunk needs raw git-format diffs to parse;
          # jjui preview commands override this back to delta per-invocation.
          diff-formatter = ":git";
          pager = [
            "hunk"
            "pager"
          ];
        };
        "--scope" = [
          {
            # NOTE: watson also mounts gitRoot at ~/git, and jj does not resolve mounts.
            "--when".repositories = lib.unique [
              "${config.me.gitRoot}/hub/alipes"
              "${config.home.homeDirectory}/git/hub/alipes"
            ];
            user.email = "denysp@alipes.com";
          }
          {
            # NOTE: watson also mounts gitRoot at ~/git, and jj does not resolve mounts.
            # Disable Watchman in ephemeral workspaces so they do not leak persistent
            # watch roots or snapshot triggers.
            "--when".workspaces = lib.unique [
              "${config.me.gitRoot}/.worktrees"
              "${config.home.homeDirectory}/git/.worktrees"
            ];
            fsmonitor = {
              backend = "none";
              watchman.register-snapshot-trigger = false;
            };
          }
        ];
      };
    };
}
