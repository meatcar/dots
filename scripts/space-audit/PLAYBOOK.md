# watson space audit playbook

Instructions for one space audit of watson. The scripts collect every number and compute the growth since the previous run; your job is to explain the changes, pick recommendations, and write the artifact section.

Model: `anthropic/claude-haiku-5-5`. The work is one script run plus a templated write-up. Switch to `anthropic/claude-sonnet-5-5` only if a script fails or its output no longer fits the sections below.

## Rules

- Change nothing on the machine. Run only `scripts/space-audit/all.sh` and the follow-up commands listed under "Judgment". Never run `nix-store --gc` in any form (`--print-dead` and `--print-roots` unlink stale GC roots), `nix-collect-garbage`, `flatpak uninstall`, `git gc`/`repack`/`prune`, `podman ... prune`, or `rm`.
- Write no scratch files, and leave `.git/info/exclude` alone; the scripts print everything you need.
- No sudo. The list of paths that need sudo is part of the output; report it, do not work around it.
- Do not redo a script's work by hand (`nix path-info`, `du` over a tree, `stat` for dates, Python over JSON). If the output does not explain something, write it under "Needs a script".

## Steps

1. Read the artifact with `end_line` 120. The newest dated section ends at the next `## ` heading; its last code block is a line starting with `space-audit-snapshot`.
2. From the repository root, pass that line to the scripts (1–2 min, about 200 lines plus the growth block):

   ```sh
   scripts/space-audit/all.sh - <<'EOF'
   space-audit-snapshot 2026-11-30T17:20 btrfs.used=... (the whole line)
   EOF
   ```

   Without a previous snapshot, run `scripts/space-audit/all.sh` and write "no previous snapshot" for growth. A block that ends in `ERROR:` means that script failed: report it and continue with the rest.

3. Write the new dated section at the top of the artifact (template below), then report back as the brief says.

## Reading the output

- `### fs`: `df` per filesystem, btrfs size/used/allocated/unallocated/free estimate, swapfile, RAM. Everything except `/boot` is one btrfs filesystem, so one line covers all mounts. Free % = free_est / size.
- `### dirs`: directories of at least 700M under `/persist/home/meatcar` and `/persist/git`, to depth 5, biggest first. A directory is hidden when one child holds 95% of it, so the child stands for it. Parents and children both appear, so do not add rows together. Sizes are GiB to one decimal. The last block lists paths `du` could not read without sudo.
- `### nix-store`: NAR sizes, which are larger than disk use because of `auto-optimise-store` hardlinks and btrfs compression. Each path counts once, in the first part that keeps it:
  1. runtime: current system, booted system, user profile, home-manager.
  2. older generations only: freed by the daily `nix-gc` on the dates in the generations list; not a recommendation.
  3. auto GC roots only: dev shells (labelled by project dir via direnv's layout hash) and `result` links. The per-root list shows what each project alone holds; "shared" is held by several.
  4. kept only by `keep-outputs`/`keep-derivations`: what a GC without those options frees. The top list names the largest.
  5. `.drv` files.
- `### git-repos`: object stores of at least 300 MiB. `loose` is objects outside packs; `git gc` packs them. `dup` is measured bytes stored in more than one pack beyond one copy; `git repack -ad` frees about that much.
- `### flatpak`: refs that no app, app runtime, or declared extension point uses, from flatpak metadata. "total 0 MB" means `flatpak uninstall --unused` would free nothing. The 25.08 GL/codecs refs are used by GNOME 50 (gearlever); they are not unused.
- `### caches`: build, test, and cache dirs in repos and home (`node_modules`, `dist`, `.devenv`, `.terraform`, repo `.cache`, `.pio`, `debug-artifacts`, ...), the largest `~/.cache` entries (including `uv`), AppImage extractions marked `stale` when no file in `~/AppImages` hashes to them, and podman images no container uses.
- `### snapshot`: one line of every size above in MiB. Copy it unchanged into your section.
- `### growth since <date>`: every snapshot size that changed by at least 1 GiB, sorted by key, so a directory sits above its children. `new` = not listed last time (it grew past 700M or appeared), `gone` = below the listing minimum or deleted. `nix.*` rows are NAR, `dir:` rows are `du`; btrfs rows are the ground truth for disk.

## Judgment

- Growth: start from `btrfs.used` and `btrfs.free`, then name the deepest rows that explain each large change (a child row explains its parent's change; say so instead of listing both). Nix NAR deltas overstate disk use; give them as NAR. Say "no change above 1 GiB" when the growth block is empty. If the btrfs change is much larger than the rows explain, say the rest is in places the scripts cannot read (`/persist/var`, see the unreadable list).
- New entries: for a `new` directory of at least 2 GiB whose name does not say what it is, you may run one `du -h -d1 <dir> | sort -rh | head` and one `git -C <repo> check-ignore -q <dir>`.
- Known, not targets: the 40G swapfile backs hibernation; older system generations, which `nix-gc` deletes on the listed dates (`--delete-older-than 14d`, `modules/nix.nix`).
- Recommendations: one row per item that frees at least 300 MiB, with the measured size and the command. Use these commands; mark the user's call where noted.
  - nix part 4: `sudo nix-store --gc --option keep-outputs false --option keep-derivations false`; to keep the saving, drop `keep-outputs`/`keep-derivations` in `modules/nix.nix`. Trade-off: dev shells and rebuilds refetch build inputs.
  - nix part 3, a project's dev shell of at least 1 GiB that the user may not need: `rm -rf ~/.cache/direnv/layouts/$(printf %s <project dir> | sha1sum | cut -c1-40)`, then a GC frees it. The user's call; `direnv allow` in that project rebuilds it.
  - `dup` in a repo: `git -C <repo> repack -ad`.
  - `loose` in a repo: `git -C <repo> gc`. The saving is unknown until it runs (blobs may not delta); say "up to <loose>". `~/Sync/notes` is synced by Syncthing, which then resyncs `.git`.
  - stale AppImage extraction: `rm -rf <path>`.
  - unused flatpak refs (only when the total is above 0): `flatpak uninstall --user --unused`.
  - podman image no container uses: `podman image prune -a` with `CONTAINER_HOST=unix:///run/user/1000/podman/podman.sock`; searxng may be started on demand, so the user decides.
  - build, test, and cache dirs (`node_modules`, `debug-artifacts`, `test-results`, `playwright-report`, `dist`, `.devenv`, `.terraform`, repo `.cache`): name the project; the user confirms in that project.
  - `~/.cache/uv`: `uv cache clean`.
  - `~/git/hub/meatcar/taxes/.wine` (about 2.4 GiB): a Wine prefix for tax software; the user's call.
- When the output shows a large area no script explains, write it under "Needs a script" in your section so the next optimizer run can add one.

## Artifact section

Add it directly below the artifact's intro line, newest first, with these parts in order:

1. Heading `## {{date:YYYY-MM-DD}} audit`.
2. One bold line: free GiB of size GiB and used %, then btrfs data and metadata used/size and unallocated GiB.
3. **Growth since <previous snapshot date>:** the changes from "Judgment", or "no change above 1 GiB".
4. `### Where the space goes`: a table of Area, Size, Notes with the store (NAR total and the five parts), swapfile, `/persist/home/meatcar` and `/persist/git` with their largest entries, and podman.
5. `### Recommendations`: a table of #, Frees, Command, Trade-off, largest first.
6. `### Could not read (no sudo)`: the unreadable paths from the dirs block on one line.
7. `### Needs a script`, only when something was not covered.
8. One line with the all.sh run time.
9. The snapshot line in a `text` code block, last.
