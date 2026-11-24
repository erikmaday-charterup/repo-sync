#!/bin/bash
# Builds a throwaway world for `RepoSync --sandbox <folder>`: three orgs on a stand-in GitHub (origins/<org>/<name>.git)
# and, unless --empty, a Code folder with one repo per back to main, stash and worktree case.
# --legacy also seeds the sandbox settings with a 1.0.1 setup (one folder, two orgs, one of them cloning) to try the update on.
# Usage: make-sandbox.sh [--empty | --legacy] <folder>   (rebuilds the folder if an earlier run made it; refuses any other folder)
set -euo pipefail

EMPTY=0
LEGACY=0
if [ "${1:-}" = "--empty" ]; then EMPTY=1; shift; elif [ "${1:-}" = "--legacy" ]; then LEGACY=1; shift; fi
[ $# -eq 1 ] || { echo "Usage: make-sandbox.sh [--empty | --legacy] <folder>" >&2; exit 2; }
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

# api: a clean feature branch with a local commit; Back to main runs at once.
make_repo sandbox-web api
git switch -q -c feature/saved-cards
commit app.txt "saved cards" "Save cards"

# web-app: a feature branch with an edited file and a new file; Back to main asks to stash.
make_repo sandbox-web web-app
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

# docs-site: on main with three worktrees: one with changes, one clean, and one whose folder was deleted.
make_repo sandbox-data docs-site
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
