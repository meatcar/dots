# watson space audit playbook

Instructions for one weekly space audit of watson. The scripts collect every number; your job is to compare them with the previous run, pick recommendations, and write the artifact section.

Model: `anthropic/claude-haiku-5-5`. The work is one script run plus a templated write-up. Switch back to `anthropic/claude-sonnet-5-5` only if a script fails or its output no longer fits the sections below.

## Rules

- Change nothing on the machine. Run only `scripts/space-audit/all.sh` and the follow-up commands listed under "Judgment". Never run `nix-store --gc` in any form (`--print-dead` and `--print-roots` unlink stale GC roots), `nix-collect-garbage`, `flatpak uninstall`, `git gc`/`repack`/`prune`, `podman ... prune`, or `rm`.
- Write no scratch files, and leave `.git/info/exclude` alone; the scripts print everything you need.
- No sudo. The list of paths that need sudo is part of the output; report it, do not work around it.

## Steps

1. From the repository root run `scripts/space-audit/all.sh` once (about 20 s, about 140 lines). It prints one `### <script>` block per script with its run time. A block that ends in `ERROR:` means that script failed: report it and continue with the rest.
2. Read the newest dated section of the artifact for last run's numbers.
3. Write the new dated section at the top of the artifact (template below), then report back as the brief says.

## Reading the output

- `### fs`: `df` per filesystem, btrfs size/used/allocated/unallocated/free estimate, swapfile, RAM. Everything except `/boot` is one btrfs filesystem, so one line covers all mounts. Free % = free_est / size.
- `### dirs`: directories of at least 700M under `/persist/home/meatcar` and `/persist/git`, biggest first. A directory is hidden when one child holds 95% of it, so the child stands for it. Sizes are GiB to one decimal (`du -h` rounds up, so 27.1G here is 28G there). The last block lists paths `du` could not read without sudo.
- `### nix-store`: NAR sizes, which are larger than disk use because of `auto-optimise-store` hardlinks and btrfs compression. "runtime closure" is what the current system, boot, user profile, and home-manager use. "build-time outputs" is kept only by `keep-outputs`/`keep-derivations` and is what a GC without those options frees. Dangling auto GC roots are listed but left alone.
- `### git-repos`: object stores of at least 300 MiB. `loose` is objects outside packs; `git gc` packs them. `dup` is measured bytes stored in more than one pack beyond one copy; `git repack -ad` frees about that much.
- `### flatpak`: refs that no app, app runtime, or declared extension point uses, from flatpak metadata. "total 0 MB" means `flatpak uninstall --unused` would free nothing. The 25.08 GL/codecs refs are used by GNOME 50 (gearlever); they are not unused.
- `### caches`: build and test output directories in repos and home (`node_modules`, `dist`, `.devenv`, `debug-artifacts`, ...), the largest caches, AppImage extractions marked `stale` when no file in `~/AppImages` hashes to them, and podman images no container uses.

## Judgment

- Growth: compare btrfs used, free, store total, build-time outputs, `/persist/home/meatcar`, `/persist/git`, and each repeated top entry with the previous section. Name changes of at least 1 GiB; say "no change above 1 GiB" otherwise.
- New entries: for a directory of at least 2 GiB that was not in the previous section, you may run one `du -h -d1 <dir> | sort -rh | head` to say what it is.
- Known, not targets: the 40G swapfile backs hibernation; the single system generation; daily GC (14d) from `modules/nix.nix`.
- Recommendations: one row per item that frees at least 300 MiB, with the measured size and the command. Use these commands; mark the user's call where noted.
  - build-time outputs: `sudo nix-store --gc --option keep-outputs false --option keep-derivations false`; to keep the saving, drop `keep-outputs`/`keep-derivations` in `modules/nix.nix`. Trade-off: dev shells and rebuilds refetch build inputs.
  - `dup` in a repo: `git -C <repo> repack -ad`.
  - `loose` in a repo: `git -C <repo> gc`. The saving is unknown until it runs (blobs may not delta); say "up to <loose>". `~/Sync/notes` is synced by Syncthing, which then resyncs `.git`.
  - stale AppImage extraction: `rm -rf <path>`.
  - unused flatpak refs (only when the total is above 0): `flatpak uninstall --user --unused`.
  - podman image no container uses: `podman image prune -a` with `CONTAINER_HOST=unix:///run/user/1000/podman/podman.sock`; searxng may be started on demand, so the user decides.
  - build/test output dirs (`debug-artifacts`, `test-results`, `playwright-report`, `dist`, `.devenv`): name the project; the user confirms in that project.
  - `~/git/hub/meatcar/taxes/.wine` (about 2.4 GiB): a Wine prefix for tax software; the user's call.
- When the output shows a large area no script explains, write it under "Needs a script" in your section so the next optimizer run can add one.

## Artifact section

Add it directly below the artifact's intro line, newest first, with these parts in order:

1. Heading `## {{date:YYYY-MM-DD}} audit`.
2. One bold line: free GiB of size GiB and used %, then btrfs data and metadata used/size and unallocated GiB.
3. **Growth since <previous date>:** the changes from "Judgment", or "no change above 1 GiB".
4. `### Where the space goes`: a table of Area, Size, Notes with the store (NAR total, runtime and build-time split), swapfile, `/persist/home/meatcar` and `/persist/git` with their largest entries, and podman.
5. `### Recommendations`: a table of #, Frees, Command, Trade-off, largest first.
6. `### Could not read (no sudo)`: the unreadable paths from the dirs block on one line.
7. `### Needs a script`, only when something was not covered.
8. One line with the all.sh run time.
