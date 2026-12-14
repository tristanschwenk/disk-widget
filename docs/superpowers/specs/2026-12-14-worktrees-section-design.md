# Worktrees section — design

Approved in conversation on 2026-12-14 (short design, small feature).

## Why

Git worktrees pile up: each one is a full checkout with its own `node_modules` and build output, created by hand, by agents or by tools (`.worktrees/`, `.oto/worktrees/`), and forgotten after the branch is merged. On 2026-12-14 four stale worktrees were part of what filled the disk. The panel should show them with enough status to tell at a glance which ones can go, and remove those safely.

## What

A "Worktrees in <base folder>" section in the panel, between Docker images and node_modules.

- Discovery: walk the base folder (same base as node_modules, depth 4) for git repositories (a folder with a `.git` directory). Skip `node_modules`, hidden folders, and do not descend into a repository. For each repository run `git worktree list --porcelain` and keep every linked worktree (not the main one), wherever it lives. Skip worktrees git marks prunable (folder gone).
- Each row: path relative to the base (absolute with `~` when outside it), branch (or "detached"), size of the whole folder, time since the last commit, and a status line:
  - merged: HEAD is an ancestor of the remote default branch (`origin/HEAD`, else `origin/main`, else `origin/master`). Otherwise, for a branch on a GitHub remote, the PR state from `gh pr list --head <branch> --state all` (merged, closed, open). Otherwise "not merged".
  - uncommitted changes: count of `git status --porcelain` lines (ignored files do not count).
  - unpushed commits: `git rev-list --count HEAD --not --remotes`.
  - locked worktrees say "locked".
- Sorted by size, largest first. Section header shows the total size.
- Loaded when the node_modules scan runs (first panel open, base folder change, Rescan).

## Remove

- A trash button only when the worktree is clean (0 changes), has 0 unpushed commits and is not locked. Otherwise no button and the row says why. Merged status is shown but not required: with nothing uncommitted and nothing unpushed, removal loses nothing.
- Inline confirmation like the other sections: "Remove worktree <name> (<size>)? Runs git worktree remove; branch <b> is kept."
- Removal re-reads the repository's worktree list and the status first, refuses if anything changed, then runs `git -C <main repo> worktree remove <path>` without `--force`. The branch is never deleted.

## Anti-goals

- Never `--force`, never `rm -rf` a worktree, never delete a branch, never `git fetch` or touch a remote. `gh` is optional and read-only.

## Left to the builder

Text of labels, layout details, timeouts (git 15 s, gh 10 s).
