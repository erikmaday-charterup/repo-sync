#!/bin/bash
# Builds a throwaway world for `RepoSync --sandbox <folder>`: three orgs on a stand-in GitHub (origins/<org>/<name>.git)
# and, unless --empty, a Code folder with one repo per back to main, stash and worktree case, and finished and unfinished
# branches in api, web-app and docs-site to try the Clean up page on. Pull requests for them are in each origin's repo-sync-pulls.json.
# --legacy also seeds the sandbox settings with a 1.0.1 setup (one folder, two orgs, one of them cloning) to try the update on.
# Usage: make-sandbox.sh [--empty | --legacy] <folder>   (rebuilds the folder if an earlier run made it; refuses any other folder)
set -euo pipefail

EMPTY=0
LEGACY=0
if [ "${1:-}" = "--empty" ]; then EMPTY=1; shift; elif [ "${1:-}" = "--legacy" ]; then LEGACY=1; shift; fi
[ $# -eq 1 ] && [ -n "$1" ] || { echo "Usage: make-sandbox.sh [--empty | --legacy] <folder>" >&2; exit 2; }
SANDBOX_SETTINGS="com.erikmaday.RepoSync.sandbox"  # RunMode.sandboxSettingsSuite in Swift
ROOT="$1"
MARKER=".repo-sync-sandbox"

if [ -e "$ROOT" ]; then
  [ -f "$ROOT/$MARKER" ] || { echo "$ROOT exists and wasn't made by this script, so it's left alone" >&2; exit 1; }
  rm -rf "$ROOT"
fi
mkdir -p "$ROOT/origins" "$ROOT/Code" "$ROOT/worktrees" "$ROOT/scratch"
ROOT="$(cd "$ROOT" && pwd -P)"
touch "$ROOT/$MARKER"

# The person's own git config (signing, hooks, templates) stays out of the throwaway repos.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME="Sandbox" GIT_AUTHOR_EMAIL="sandbox@example.com"
export GIT_COMMITTER_NAME="Sandbox" GIT_COMMITTER_EMAIL="sandbox@example.com"
FAKE_GITHUB="https://github.com/"

commit() { # commit <file> <line> <message>
  echo "$2" >> "$1"
  git add "$1"
  git commit -q -m "$3"
}

# aged <days> <command...>: runs a command as if it were <days> ago, so a branch's commits and its reflog agree on when it last moved.
aged() {
  local when="@$(( $(date +%s) - $1 * 86400 )) +0000"
  shift
  GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when" "$@"
}

# land <org> <name> <branch> <merge|squash>: merges a pushed branch into main on the stand-in GitHub, deletes it there and fetches the result here.
land() {
  local org="$1" name="$2" branch="$3" how="$4" scratch="$ROOT/scratch/land-$2"
  git clone -q "$ROOT/origins/$org/$name.git" "$scratch"
  (
    cd "$scratch"
    if [ "$how" = merge ]; then
      git merge -q --no-ff -m "Merge $branch" "origin/$branch"
    else
      said="$(git merge -q --squash "origin/$branch" 2>&1)" || { echo "$said" >&2; exit 1; }  # -q still says it stopped before committing
      git commit -q -m "Squash $branch"
    fi
    git push -q origin main
    git push -q origin --delete "$branch"
  )
  rm -rf "$scratch"
  git fetch -q --prune origin
}

# pull <number> <branch> <commit> <open|closed|merged>: one pull request, in the shape GitHub's API lists it.
pull() {
  local state="$4" merged_at=null
  if [ "$state" = merged ]; then
    merged_at="\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\""
    state=closed
  fi
  printf '{"number":%s,"state":"%s","merged_at":%s,"head":{"ref":"%s","sha":"%s"},"base":{"ref":"main"}}' "$1" "$state" "$merged_at" "$2" "$3"
}

# write_pulls <org> <name> <pull>...: the file the stand-in GitHub answers pull request lookups from, for the head branch asked about.
write_pulls() {
  local file="$ROOT/origins/$1/$2.git/repo-sync-pulls.json" separator=""
  shift 2
  {
    printf '['
    for entry in "$@"; do
      printf '%s%s' "$separator" "$entry"
      separator=","
    done
    printf ']\n'
  } > "$file"
}

# make_origin <org> <name> [default-branch]: a bare repo with two commits on the stand-in GitHub.
make_origin() {
  local org="$1" name="$2" branch="${3:-main}" seed="$ROOT/scratch/$2"
  git init -q -b "$branch" "$seed"
  (cd "$seed" && commit README.md "# $name" "Start $name" && commit app.txt "first line" "Add app")
  mkdir -p "$ROOT/origins/$org"
  git clone -q --bare "$seed" "$ROOT/origins/$org/$name.git"
}

# make_repo <org> <name> [default-branch]: an origin, cloned into Code/<name>.
# The clone's origin reads as a GitHub URL so Repo Sync finds it, but any fetch resolves to the local bare repo.
make_repo() {
  make_origin "$@"
  local org="$1" name="$2"
  git clone -q "$ROOT/origins/$org/$name.git" "$ROOT/Code/$name"
  cd "$ROOT/Code/$name"
  git config "url.$ROOT/origins/.insteadOf" "$FAKE_GITHUB"
  git remote set-url origin "$FAKE_GITHUB$org/$name.git"
}

# Repos only on the stand-in GitHub, for onboarding to offer; prototypes is archived, so it can't be cloned.
make_origin sandbox-web marketing-site
make_origin sandbox-data analytics
make_origin sandbox-data etl-jobs
make_origin sandbox-labs ml-experiments
make_origin sandbox-labs prototypes
touch "$ROOT/origins/sandbox-labs/prototypes.git/repo-sync-archived"

if [ "$EMPTY" -eq 1 ]; then
  for pair in sandbox-web:storefront sandbox-web:api sandbox-web:web-app sandbox-data:billing-service sandbox-web:admin-portal \
              sandbox-data:infra sandbox-web:mobile-app sandbox-web:checkout-service sandbox-data:docs-site; do
    make_origin "${pair%%:*}" "${pair#*:}"
  done
  rm -rf "$ROOT/scratch"
  echo "Sandbox ready at $ROOT (empty Code folder, three orgs to clone from)"
  echo "Run it from the app bundle, which keeps it out of the Dock (the real app keeps running):"
  echo "  scripts/build-app.sh --no-install && open -n \".build/Repo Sync.app\" --args --sandbox \"$ROOT\""
  exit 0
fi

# storefront: on main and clean, so it never shows in Off main.
make_repo sandbox-web storefront

# api: finished branches for Clean up, then a clean feature branch with a local commit; Back to main runs at once.
make_repo sandbox-web api
echo ".env" >> "$(git rev-parse --git-path info/exclude)"
# fix/rate-limits: merged by a merge commit and deleted on GitHub.
aged 21 git switch -q -c fix/rate-limits
aged 21 commit rate-limits.txt "limit per key" "Limit requests per key"
git push -q -u origin fix/rate-limits
git switch -q main
land sandbox-web api fix/rate-limits merge
# feature/login-form: squashed into main by pull request 98, so only GitHub can say it's done; the pull request is merged.
aged 30 git switch -q -c feature/login-form
aged 30 commit login-form.txt "form" "Add the login form"
aged 30 commit login-form.txt "validation" "Validate the login form"
git push -q -u origin feature/login-form
login_tip="$(git rev-parse HEAD)"
git switch -q main
land sandbox-web api feature/login-form squash
# fix/nav-focus: merged and deleted on GitHub, with a clean folder inside Code.
aged 9 git switch -q -c fix/nav-focus
aged 9 commit nav-focus.txt "focus" "Keep focus in the nav"
git push -q -u origin fix/nav-focus
git switch -q main
git worktree add -q "$ROOT/Code/trees/api-nav-focus" fix/nav-focus
land sandbox-web api fix/nav-focus merge
# fix/env-config: the same, with an ignored .env in its folder.
aged 12 git switch -q -c fix/env-config
aged 12 commit env-config.txt "config" "Read settings from the environment"
git push -q -u origin fix/env-config
git switch -q main
git worktree add -q "$ROOT/Code/trees/api-env-config" fix/env-config
echo "API_KEY=sandbox-key" > "$ROOT/Code/trees/api-env-config/.env"
land sandbox-web api fix/env-config merge
# fix/old-layout: the same, with its folder outside Code, which Repo Sync reads only when asked.
aged 14 git switch -q -c fix/old-layout
aged 14 commit old-layout.txt "layout" "Drop the old layout"
git push -q -u origin fix/old-layout
git switch -q main
git worktree add -q "$ROOT/worktrees/api-old-layout" fix/old-layout
land sandbox-web api fix/old-layout merge
git merge -q --ff-only origin/main
# chore/cache-headers: cut now, so it's ready but stays unticked for a day.
git branch -q chore/cache-headers main
# staging: nothing to add to main, but still on GitHub, so it's ready but not ticked.
git push -q origin main:refs/heads/staging
git fetch -q origin
aged 60 git branch -q --track staging origin/staging
write_pulls sandbox-web api "$(pull 98 feature/login-form "$login_tip" merged)"
git switch -q -c feature/saved-cards
commit app.txt "saved cards" "Save cards"

# web-app: unfinished branches for Clean up, then a feature branch with an edited file and a new file; Back to main asks to stash.
make_repo sandbox-web web-app
# spike/new-cache: two commits that were never pushed.
aged 120 git switch -q -c spike/new-cache
aged 120 commit new-cache.txt "write-through" "Try a write-through cache"
aged 120 commit new-cache.txt "cold starts" "Measure cold starts"
git switch -q main
# spike/long-history: twelve commits that were never pushed, more than a row lists.
aged 45 git switch -q -c spike/long-history
for step in 1 2 3 4 5 6 7 8 9 10 11 12; do aged 45 commit long-history.txt "step $step" "Prototype step $step"; done
git switch -q main
# feature/offline: pushed, and its pull request was closed without merging.
aged 60 git switch -q -c feature/offline
aged 60 commit offline.txt "cache" "Keep pages for offline use"
git push -q -u origin feature/offline
offline_tip="$(git rev-parse HEAD)"
git switch -q main
# feature/checkout-v2: pushed, with an open pull request.
aged 6 git switch -q -c feature/checkout-v2
aged 6 commit checkout-v2.txt "steps" "Split checkout into steps"
git push -q -u origin feature/checkout-v2
checkout_tip="$(git rev-parse HEAD)"
git switch -q main
write_pulls sandbox-web web-app "$(pull 64 feature/offline "$offline_tip" closed)" "$(pull 91 feature/checkout-v2 "$checkout_tip" open)"
git switch -q -c feature/checkout-redesign
commit app.txt "redesign" "Start redesign"
echo "work in progress" >> app.txt
echo "draft" > notes.txt

# billing-service: stopped mid-rebase on a conflict; Back to main is blocked.
make_repo sandbox-data billing-service
git switch -q -c feature/invoices
commit app.txt "invoices" "Invoices"
git switch -q main
commit app.txt "hotfix" "Hotfix on main"
git switch -q feature/invoices
git rebase main >/dev/null 2>&1 || true

# admin-portal: default branch is master; the label reads Back to master.
make_repo sandbox-web admin-portal master
git switch -q -c fix/typo
commit README.md "typo fixed" "Fix typo"

# infra: detached at an older commit that main still contains.
make_repo sandbox-data infra
git switch -q --detach HEAD~1

# mobile-app: on main with three stashes:
# one from feature/login, which has moved on since; one from feature/old-idea, which was deleted;
# and the person's own stash, which Repo Sync doesn't list.
make_repo sandbox-web mobile-app
git switch -q -c feature/login
commit app.txt "login form" "Login form"
echo "login tweak" >> app.txt
git stash push -q -m "repo-sync: from feature/login"
commit app.txt "login button" "Login button"
commit README.md "login docs" "Login docs"
git switch -q -c feature/old-idea main
echo "old idea" >> app.txt
git stash push -q -m "repo-sync: from feature/old-idea"
git switch -q main
git branch -q -D feature/old-idea
echo "my own change" >> README.md
git stash push -q -m "my own stash"

# checkout-service: on main with a stash from feature/coupons, which hasn't moved; Restore puts it straight back.
make_repo sandbox-web checkout-service
git switch -q -c feature/coupons
commit app.txt "coupons" "Coupons"
echo "coupon edge case" >> app.txt
git stash push -q -m "repo-sync: from feature/coupons"
git switch -q main

# docs-site: on main with three worktrees: one with changes, one clean, and one whose folder was deleted,
# all outside Code, plus branches merged and deleted on GitHub whose folders inside Code Clean up has to keep.
make_repo sandbox-data docs-site
echo ".claude/" >> "$(git rev-parse --git-path info/exclude)"
echo "vendor-copy/" >> "$(git rev-parse --git-path info/exclude)"
# fix/footer-links: its folder has a changed file and a new one.
aged 10 git switch -q -c fix/footer-links
aged 10 commit footer-links.txt "footer" "Fix the footer links"
git push -q -u origin fix/footer-links
git switch -q main
git worktree add -q "$ROOT/Code/trees/docs-site-footer" fix/footer-links
land sandbox-data docs-site fix/footer-links merge
echo "half-fixed footer" >> "$ROOT/Code/trees/docs-site-footer/README.md"
echo "scratch" > "$ROOT/Code/trees/docs-site-footer/todo.txt"
# fix/search-box: its folder is locked.
aged 15 git switch -q -c fix/search-box
aged 15 commit search-box.txt "search" "Focus the search box"
git push -q -u origin fix/search-box
git switch -q main
git worktree add -q "$ROOT/Code/trees/docs-site-search" fix/search-box
git worktree lock --reason "on a USB drive" "$ROOT/Code/trees/docs-site-search"
land sandbox-data docs-site fix/search-box merge
# feature/previews: its folder has another worktree inside it, which has a branch of its own.
aged 20 git switch -q -c feature/previews
aged 20 commit previews.txt "previews" "Add page previews"
git push -q -u origin feature/previews
git switch -q main
git worktree add -q "$ROOT/Code/trees/docs-site-previews" feature/previews
aged 5 git worktree add -q -b feature/previews-inner "$ROOT/Code/trees/docs-site-previews/.claude/worktrees/previews-inner" main
land sandbox-data docs-site feature/previews merge
# feature/vendor-copy: its folder has a separate repo inside it, with work that exists nowhere else.
aged 25 git switch -q -c feature/vendor-copy
aged 25 commit vendor-copy.txt "vendor" "Vendor the docs theme"
git push -q -u origin feature/vendor-copy
git switch -q main
git worktree add -q "$ROOT/Code/trees/docs-site-vendor" feature/vendor-copy
git init -q -b main "$ROOT/Code/trees/docs-site-vendor/vendor-copy"
echo "unsaved theme tweak" > "$ROOT/Code/trees/docs-site-vendor/vendor-copy/tweak.txt"
land sandbox-data docs-site feature/vendor-copy merge
git merge -q --ff-only origin/main
git worktree add -q -b hotfix/links "$ROOT/worktrees/docs-site-hotfix"
echo "half-fixed link" >> "$ROOT/worktrees/docs-site-hotfix/README.md"
echo "scratch" > "$ROOT/worktrees/docs-site-hotfix/todo.txt"
git worktree add -q -b preview/landing "$ROOT/worktrees/docs-site-preview"
git worktree add -q -b spike/search "$ROOT/worktrees/docs-site-gone"
rm -rf "$ROOT/worktrees/docs-site-gone"

rm -rf "$ROOT/scratch"

if [ "$LEGACY" -eq 1 ]; then
  # Only the sandbox's own settings, never the app's real ones. The suite is cleared so an earlier run's new settings don't hide the old keys.
  defaults delete "$SANDBOX_SETTINGS" >/dev/null 2>&1 || true
  defaults write "$SANDBOX_SETTINGS" folderPath -string "$ROOT/Code"
  defaults write "$SANDBOX_SETTINGS" repoFilter -string organizations
  defaults write "$SANDBOX_SETTINGS" organizations -string "sandbox-web, sandbox-data"
  defaults write "$SANDBOX_SETTINGS" cloneOrgs -array sandbox-web
  # The app clears the sandbox settings on a launch with no support folder, so it's made here to keep the seeded ones.
  mkdir -p "$ROOT/support"
  echo "Sandbox ready at $ROOT with 1.0.1 settings: $ROOT/Code, organizations sandbox-web and sandbox-data, cloning sandbox-web"
else
  echo "Sandbox ready at $ROOT"
fi
echo "Run it from the app bundle, which keeps it out of the Dock (the real app keeps running):"
echo "  scripts/build-app.sh --no-install && open -n \".build/Repo Sync.app\" --args --sandbox \"$ROOT\""
