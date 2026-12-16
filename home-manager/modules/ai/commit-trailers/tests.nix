{
  lib,
  pkgs,
  runCommand,
  writeText,
  gitFull,
  jujutsu,
  shellcheck,
}:
let
  trailers = pkgs.callPackage ./package.nix { };
  wrappedJj = trailers.wrapJujutsu jujutsu;
  jjConfig = (pkgs.formats.toml { }).generate "jj-commit-trailers-test.toml" {
    user = {
      name = "Test User";
      email = "test@example.com";
    };
    ui = {
      paginate = "never";
      default-command = "status";
    };
    aliases.l = [
      "log"
      "--no-graph"
      "-r"
      "@"
      "-T"
      "description"
    ];
    templates.commit_trailers = trailers.commitTrailersTemplate;
  };
  allCommentTemplate = writeText "git-comment-template" ''

    # comment-only template
    #
  '';
in
runCommand "ai-commit-trailers-check"
  {
    nativeBuildInputs = [
      gitFull
      wrappedJj
      shellcheck
    ];
  }
  ''
    set -eu

    fail() {
      printf 'FAIL: %s\n' "$1" >&2
      exit 1
    }

    assert_eq() {
      label=$1
      expected=$2
      actual=$3
      if [ "$actual" != "$expected" ]; then
        printf 'FAIL [%s]\n--- expected ---\n%s\n--- actual ---\n%s\n' "$label" "$expected" "$actual" >&2
        exit 1
      fi
    }

    # 1. Static lint (strict POSIX sh)
    shellcheck -s sh ${./resolve.sh} ${./prepare-commit-msg.sh} ${./jj-wrapper.sh}

    # 2. Packaging checks on wrapped jj
    test -x ${wrappedJj}/bin/jj
    test -f ${wrappedJj}/share/man/man1/jj.1.gz
    test -f ${wrappedJj}/share/fish/vendor_completions.d/jj.fish
    assert_eq "lib.getExe wrappedJj" "${wrappedJj}/bin/jj" "${lib.getExe wrappedJj}"

    # 3. Unit tests for resolve.sh
    run_resolve() {
      env -i PATH="$PATH" "$@" sh -c '
        set -eu
        . ${trailers.resolveLib}
        resolve_agent_trailers
        printf "%s|%s|%s|%s" "$AGENT_KIND" "$AGENT_CO_AUTHOR" "$AGENT_SESSION" "$AGENT_AMP_THREAD"
      '
    }

    assert_eq "resolve human" "|||" "$(run_resolve)"
    assert_eq "resolve antigravity" \
      "antigravity|Antigravity <200291788+gemini-code-assist@users.noreply.github.com>|conv-1|" \
      "$(run_resolve ANTIGRAVITY_AGENT=1 ANTIGRAVITY_CONVERSATION_ID=conv-1 T3CODE_THREAD_ID=t3-ignored)"
    assert_eq "resolve codex" \
      "codex|Codex <noreply@openai.com>|codex-1|" \
      "$(run_resolve CODEX_THREAD_ID=codex-1)"
    assert_eq "resolve codex CI only" \
      "codex|Codex <noreply@openai.com>||" \
      "$(run_resolve CODEX_CI=1)"
    assert_eq "resolve codex CI=0 ignored" \
      "|||" \
      "$(run_resolve CODEX_CI=0)"
    assert_eq "resolve pi" \
      "pi|Pi <noreply@pi.dev>|pi-1|" \
      "$(run_resolve PI_SESSION_ID=pi-1)"
    assert_eq "resolve claude without session" \
      "claude|Claude <noreply@anthropic.com>||" \
      "$(run_resolve CLAUDECODE=1)"
    assert_eq "resolve claude with session" \
      "claude|Claude <noreply@anthropic.com>|cl-1|" \
      "$(run_resolve CLAUDECODE=1 CLAUDE_SESSION_ID=cl-1)"
    assert_eq "resolve claude=0 ignored" \
      "|||" \
      "$(run_resolve CLAUDECODE=0)"
    assert_eq "resolve amp bare id" \
      "amp|Amp <amp@ampcode.com>|T-abc-123|https://ampcode.com/threads/T-abc-123" \
      "$(run_resolve AMP_CURRENT_THREAD_ID=T-abc-123)"
    assert_eq "resolve amp url id" \
      "amp|Amp <amp@ampcode.com>|https://ampcode.com/threads/T-xyz|https://ampcode.com/threads/T-xyz" \
      "$(run_resolve AMP_THREAD_ID=https://ampcode.com/threads/T-xyz)"
    assert_eq "resolve amp disable flags" \
      "amp||T-abc-123|" \
      "$(run_resolve AMP_CURRENT_THREAD_ID=T-abc-123 AMP_DISABLE_AMP_COAUTHOR_TRAILER=1 AMP_DISABLE_AMP_THREAD_TRAILER=1)"
    assert_eq "precedence antigravity+codex" \
      "codex|Codex <noreply@openai.com>|c1|" \
      "$(run_resolve ANTIGRAVITY_AGENT=1 ANTIGRAVITY_CONVERSATION_ID=a1 CODEX_THREAD_ID=c1)"
    assert_eq "precedence antigravity+claude" \
      "claude|Claude <noreply@anthropic.com>|cl1|" \
      "$(run_resolve ANTIGRAVITY_AGENT=1 CLAUDECODE=1 CLAUDE_SESSION_ID=cl1)"
    assert_eq "precedence codex+pi" \
      "pi|Pi <noreply@pi.dev>|p1|" \
      "$(run_resolve CODEX_THREAD_ID=c1 PI_SESSION_ID=p1)"
    assert_eq "precedence amp+codex" \
      "amp|Amp <amp@ampcode.com>|T-1|https://ampcode.com/threads/T-1" \
      "$(run_resolve AMP_CURRENT_THREAD_ID=T-1 CODEX_THREAD_ID=c1)"
    assert_eq "escape hatch NO_AGENT_TRAILERS=1" \
      "|||" \
      "$(run_resolve NO_AGENT_TRAILERS=1 CODEX_THREAD_ID=c1)"
    assert_eq "escape hatch NO_AGENT_TRAILERS=0 keeps active" \
      "codex|Codex <noreply@openai.com>|c1|" \
      "$(run_resolve NO_AGENT_TRAILERS=0 CODEX_THREAD_ID=c1)"
    nl_val=$(printf 'line1\nFake: evil\r\t')
    assert_eq "sanitize strips control chars" \
      "pi|Pi <noreply@pi.dev>|line1Fake: evil|" \
      "$(run_resolve PI_SESSION_ID="$nl_val")"

    # 4. Git prepare-commit-msg end-to-end tests
    tmp=$(mktemp -d)
    export HOME="$tmp/home"
    mkdir -p "$HOME"
    export GIT_CONFIG_GLOBAL="$tmp/gitconfig"
    export GIT_CONFIG_NOSYSTEM=1
    cat >"$GIT_CONFIG_GLOBAL" <<EOF
    [user]
      name = Test User
      email = test@example.com
    [init]
      defaultBranch = main
    [commit]
      gpgsign = false
      template = ${allCommentTemplate}
    [hook "agent-trailers"]
      event = prepare-commit-msg
      command = ${lib.getExe trailers.gitHook}
    EOF

    git init -q "$tmp/git-repo"
    cd "$tmp/git-repo"

    git_run() {
      env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 git "$@"
    }

    # Human shell: untouched
    echo 1 >f
    git add f
    git_run commit -q -m "feat: human"
    assert_eq "git human" "feat: human" "$(git log -1 --format=%B | sed '/^$/d')"

    # Codex: adds both trailers
    echo 2 >f
    git add f
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      CODEX_THREAD_ID=codex-42 git commit -q -m "feat: codex"
    assert_eq "git codex" "$(printf 'feat: codex\n\nCo-authored-by: Codex <noreply@openai.com>\nAgent-Session: codex-42')" \
      "$(git log -1 --format=%B | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"

    # Antigravity: adds both trailers
    echo 3 >f
    git add f
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      ANTIGRAVITY_AGENT=1 ANTIGRAVITY_CONVERSATION_ID=ag-99 git commit -q -m "feat: ag"
    assert_eq "git antigravity" "$(printf 'feat: ag\n\nCo-authored-by: Antigravity <200291788+gemini-code-assist@users.noreply.github.com>\nAgent-Session: ag-99')" \
      "$(git log -1 --format=%B | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"

    # Claude with existing Co-Authored-By (Title Case) + CLAUDE_SESSION_ID: dedupes key, adds Agent-Session
    echo 4 >f
    git add f
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      CLAUDECODE=1 CLAUDE_SESSION_ID=cl-77 git commit -q -m "$(printf 'feat: claude\n\nCo-Authored-By: Claude Opus 4 <noreply@anthropic.com>')"
    assert_eq "git claude dedup + session" \
      "$(printf 'feat: claude\n\nCo-Authored-By: Claude Opus 4 <noreply@anthropic.com>\nAgent-Session: cl-77')" \
      "$(git log -1 --format=%B | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"

    # Claude without CLAUDE_SESSION_ID: adds Co-authored-by only, no blank Agent-Session
    echo 5 >f
    git add f
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      CLAUDECODE=1 git commit -q -m "feat: claude no sess"
    assert_eq "git claude no session" \
      "$(printf 'feat: claude no sess\n\nCo-authored-by: Claude <noreply@anthropic.com>')" \
      "$(git log -1 --format=%B | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"

    # Amp env: untouched in git
    echo 6 >f
    git add f
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      AMP_CURRENT_THREAD_ID=T-amp-1 git commit -q -m "feat: amp"
    assert_eq "git amp untouched" "feat: amp" "$(git log -1 --format=%B | sed '/^$/d')"

    # Outer agent env + existing Amp-Thread-ID trailer: untouched
    echo 7 >f
    git add f
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      CODEX_THREAD_ID=c1 git commit -q -m "$(printf 'feat: amp trailer\n\nAmp-Thread-ID: https://ampcode.com/threads/T-1')"
    assert_eq "git existing Amp-Thread-ID untouched" \
      "$(printf 'feat: amp trailer\n\nAmp-Thread-ID: https://ampcode.com/threads/T-1')" \
      "$(git log -1 --format=%B | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"

    # Amend --no-edit ($2=commit) on human commit: must not stamp agent
    echo 8 >f
    git add f
    git_run commit -q -m "feat: human base"
    echo 9 >f
    git add f
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      CODEX_THREAD_ID=c1 git commit -q --amend --no-edit
    assert_eq "git amend --no-edit untouched" "feat: human base" "$(git log -1 --format=%B | sed '/^$/d')"

    # Autosquash commits (--squash and --fixup pass $2=message): untouched
    echo 10 >f
    git add f
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      CODEX_THREAD_ID=c1 git commit -q --squash=HEAD --no-edit
    if git log -1 --format=%B | grep -q 'Co-authored-by:'; then
      fail "git commit --squash should not add Co-authored-by"
    fi

    echo 10b >f
    git add f
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      CODEX_THREAD_ID=c1 git commit -q --fixup=HEAD
    if git log -1 --format=%B | grep -q 'Co-authored-by:'; then
      fail "git commit --fixup should not add Co-authored-by"
    fi

    # Merge ($2=merge): untouched
    git checkout -q -b side HEAD~2
    echo side >side.txt
    git add side.txt
    git_run commit -q -m "feat: side commit"
    git checkout -q main
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      CODEX_THREAD_ID=c1 git merge -q --no-ff --no-edit side
    if git log -1 --format=%B | grep -q 'Co-authored-by:'; then
      fail "git merge should not add Co-authored-by"
    fi

    # Cherry-pick (CHERRY_PICK_HEAD): untouched
    git checkout -q -b pick-src HEAD~3
    echo pick >pick.txt
    git add pick.txt
    git_run commit -q -m "feat: to pick"
    pick_sha=$(git rev-parse HEAD)
    git checkout -q main
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      CODEX_THREAD_ID=c1 git cherry-pick -x "$pick_sha" >/dev/null
    if git log -1 --format=%B | grep -q 'Co-authored-by:'; then
      fail "git cherry-pick should not add Co-authored-by"
    fi

    # Clean reverts use "message" without REVERT_HEAD.
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      CODEX_THREAD_ID=c1 git revert --no-edit HEAD >/dev/null
    if git log -1 --format=%B | grep -Eq '^(Co-authored-by|Agent-Session):'; then
      fail "git revert should not add agent trailers"
    fi

    # A manually authored message with a revert-like title is still attributed.
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      CODEX_THREAD_ID=c1 git commit -q --allow-empty -m 'Revert "manual"'
    git log -1 --format=%B | grep -qx 'Agent-Session: c1' || fail "manual revert message lost attribution"

    # Empty -m "" must fail (not turn into a trailer-only commit)
    echo 11 >f
    git add f
    if env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      CODEX_THREAD_ID=c1 git commit -q -m "" 2>/dev/null; then
      fail "git commit with empty -m should abort, not commit trailers"
    fi

    # Template mode ($2=template) with all-comment file must remain untouched
    cp ${allCommentTemplate} "$tmp/tpl-msg"
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      CODEX_THREAD_ID=c1 ${lib.getExe trailers.gitHook} "$tmp/tpl-msg" template
    cmp -s ${allCommentTemplate} "$tmp/tpl-msg" || fail "template mode modified comment-only message"

    # Coexistence with repo-local .git/hooks/prepare-commit-msg
    cat >"$tmp/git-repo/.git/hooks/prepare-commit-msg" <<'EOF'
    #!/bin/sh
    printf '\nLocal-Hook: ran\n' >>"$1"
    EOF
    chmod +x "$tmp/git-repo/.git/hooks/prepare-commit-msg"
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      PI_SESSION_ID=pi-local git commit -q -m "feat: both hooks"
    msg=$(git log -1 --format=%B)
    printf '%s\n' "$msg" | grep -q '^Local-Hook: ran$' || fail "repo-local hook did not run"
    printf '%s\n' "$msg" | grep -q '^Co-authored-by: Pi <noreply@pi.dev>$' || fail "config hook did not run alongside local hook"
    printf '%s\n' "$msg" | grep -q '^Agent-Session: pi-local$' || fail "Agent-Session missing alongside local hook"
    rm "$tmp/git-repo/.git/hooks/prepare-commit-msg"

    # NO_AGENT_TRAILERS=1 disables git hook
    echo 12 >f
    git add f
    env -i PATH="$PATH" HOME="$HOME" GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_NOSYSTEM=1 \
      NO_AGENT_TRAILERS=1 CODEX_THREAD_ID=c1 git commit -q -m "feat: opted out"
    assert_eq "git NO_AGENT_TRAILERS=1" "feat: opted out" "$(git log -1 --format=%B | sed '/^$/d')"

    # 5. jj wrapper + commit_trailers template end-to-end tests
    export JJ_CONFIG="${jjConfig}"

    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj git init "$tmp/jj-repo" >/dev/null 2>&1
    cd "$tmp/jj-repo"

    # Human shell: untouched
    echo a >a.txt
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj describe -m "feat: jj human" >/dev/null 2>&1
    assert_eq "jj human" "feat: jj human" "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @ --no-graph -T 'description')"

    # Codex: describe, commit, new, squash
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" CODEX_THREAD_ID=cx-1 jj describe -m "feat: jj codex" >/dev/null 2>&1
    assert_eq "jj codex describe" \
      "$(printf 'feat: jj codex\n\nCo-authored-by: Codex <noreply@openai.com>\nAgent-Session: cx-1')" \
      "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @ --no-graph -T 'description')"

    echo b >b.txt
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" CODEX_THREAD_ID=cx-2 jj commit -m "feat: jj commit" >/dev/null 2>&1
    assert_eq "jj codex commit" \
      "$(printf 'feat: jj commit\n\nCo-authored-by: Codex <noreply@openai.com>\nAgent-Session: cx-2')" \
      "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @- --no-graph -T 'description')"

    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" PI_SESSION_ID=pi-9 jj new -m "feat: jj new" >/dev/null 2>&1
    assert_eq "jj pi new" \
      "$(printf 'feat: jj new\n\nCo-authored-by: Pi <noreply@pi.dev>\nAgent-Session: pi-9')" \
      "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @ --no-graph -T 'description')"

    echo c >c.txt
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" ANTIGRAVITY_AGENT=1 ANTIGRAVITY_CONVERSATION_ID=ag-7 \
      jj new -m "feat: child" >/dev/null 2>&1
    echo d >d.txt
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" ANTIGRAVITY_AGENT=1 ANTIGRAVITY_CONVERSATION_ID=ag-7 \
      jj squash -m "feat: squashed" >/dev/null 2>&1
    assert_eq "jj antigravity squash" \
      "$(printf 'feat: squashed\n\nCo-authored-by: Antigravity <200291788+gemini-code-assist@users.noreply.github.com>\nAgent-Session: ag-7')" \
      "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @- --no-graph -T 'description')"

    # Claude case-insensitive dedup + optional session
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" CLAUDECODE=1 CLAUDE_SESSION_ID=cl-5 \
      jj describe -m "$(printf 'feat: claude\n\nCo-Authored-By: Claude Opus 4 <noreply@anthropic.com>')" >/dev/null 2>&1
    assert_eq "jj claude dedup + session" \
      "$(printf 'feat: claude\n\nCo-Authored-By: Claude Opus 4 <noreply@anthropic.com>\nAgent-Session: cl-5')" \
      "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @ --no-graph -T 'description')"

    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" CLAUDECODE=1 \
      jj describe -m "feat: claude no sess" >/dev/null 2>&1
    assert_eq "jj claude no session" \
      "$(printf 'feat: claude no sess\n\nCo-authored-by: Claude <noreply@anthropic.com>')" \
      "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @ --no-graph -T 'description')"

    # Amp in jj: native parity (Co-authored-by: Amp + Amp-Thread-ID, no Agent-Session)
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" AMP_CURRENT_THREAD_ID=T-abc-123 \
      jj describe -m "feat: amp jj" >/dev/null 2>&1
    assert_eq "jj amp parity" \
      "$(printf 'feat: amp jj\n\nCo-authored-by: Amp <amp@ampcode.com>\nAmp-Thread-ID: https://ampcode.com/threads/T-abc-123')" \
      "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @ --no-graph -T 'description')"

    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" AMP_CURRENT_THREAD_ID=T-abc-123 AMP_DISABLE_AMP_COAUTHOR_TRAILER=1 \
      jj describe -m "feat: amp no coauthor" >/dev/null 2>&1
    assert_eq "jj amp disable coauthor" \
      "$(printf 'feat: amp no coauthor\n\nAmp-Thread-ID: https://ampcode.com/threads/T-abc-123')" \
      "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @ --no-graph -T 'description')"

    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" AMP_CURRENT_THREAD_ID=T-abc-123 AMP_DISABLE_AMP_THREAD_TRAILER=1 \
      jj describe -m "feat: amp no thread" >/dev/null 2>&1
    assert_eq "jj amp disable thread" \
      "$(printf 'feat: amp no thread\n\nCo-authored-by: Amp <amp@ampcode.com>')" \
      "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @ --no-graph -T 'description')"

    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" AMP_CURRENT_THREAD_ID=T-abc-123 \
      AMP_DISABLE_AMP_COAUTHOR_TRAILER=1 AMP_DISABLE_AMP_THREAD_TRAILER=1 \
      jj describe -m "feat: amp both disabled" >/dev/null 2>&1
    assert_eq "jj amp both disabled" \
      "feat: amp both disabled" \
      "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @ --no-graph -T 'description')"

    # Existing Amp-Thread-ID prevents Agent-Session under outer agent env
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" CODEX_THREAD_ID=cx-9 \
      jj describe -m "$(printf 'feat: existing amp\n\nCo-authored-by: Amp <amp@ampcode.com>\nAmp-Thread-ID: https://ampcode.com/threads/T-9')" >/dev/null 2>&1
    assert_eq "jj existing Amp-Thread-ID suppresses Agent-Session" \
      "$(printf 'feat: existing amp\n\nCo-authored-by: Amp <amp@ampcode.com>\nAmp-Thread-ID: https://ampcode.com/threads/T-9')" \
      "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @ --no-graph -T 'description')"

    # Clearing description stays empty
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" CODEX_THREAD_ID=cx-1 jj describe -m "" >/dev/null 2>&1
    assert_eq "jj clear description" "" "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @ --no-graph -T 'description')"

    # Adversarial TOML session values
    for bad_id in 'a\"b' '12345' 'true' 'has spaces & %s'; do
      env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" CODEX_THREAD_ID="$bad_id" \
        jj describe -m "feat: toml" >/dev/null 2>&1
      assert_eq "jj toml $bad_id" \
        "$(printf 'feat: toml\n\nCo-authored-by: Codex <noreply@openai.com>\nAgent-Session: %s' "$bad_id")" \
        "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @ --no-graph -T 'description')"
    done

    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" PI_SESSION_ID="$nl_val" \
      jj describe -m "feat: nl" >/dev/null 2>&1
    assert_eq "jj newline sanitized" \
      "$(printf 'feat: nl\n\nCo-authored-by: Pi <noreply@pi.dev>\nAgent-Session: line1Fake: evil')" \
      "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @ --no-graph -T 'description')"

    # CLI smoke under agent env
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" CODEX_THREAD_ID=cx-1 jj --version >/dev/null
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" CODEX_THREAD_ID=cx-1 jj --help >/dev/null
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" CODEX_THREAD_ID=cx-1 jj util completion fish >/dev/null
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" CODEX_THREAD_ID=cx-1 jj >/dev/null
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" CODEX_THREAD_ID=cx-1 jj l >/dev/null
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" CODEX_THREAD_ID=cx-1 COMPLETE=fish jj -- jj st >/dev/null
    env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" NO_AGENT_TRAILERS=1 CODEX_THREAD_ID=cx-1 \
      jj describe -m "feat: jj opted out" >/dev/null 2>&1
    assert_eq "jj NO_AGENT_TRAILERS=1" "feat: jj opted out" \
      "$(env -i PATH="$PATH" HOME="$HOME" JJ_CONFIG="$JJ_CONFIG" jj log -r @ --no-graph -T 'description')"

    touch "$out"
  ''
