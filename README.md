# Repo Sync

A menu bar app that keeps the main branch current in every GitHub repo in the folders you choose.

On a schedule (hourly by default) it fetches each repo and fast-forwards its default branch when that's safe. A sync never touches your feature branches, never stashes, and never merges. If the default branch has uncommitted changes or local commits, it skips that repo and tells you why.

## Get the app

1. Download [Repo-Sync.zip](https://github.com/erikmaday-charterup/repo-sync/releases/latest/download/Repo-Sync.zip) and unzip it. It always points at the latest release.
2. Drag **Repo Sync** into your Applications folder and open it.
3. macOS will say it can't verify the app. Click **Done**, then open **System Settings**, go to **Privacy & Security**, scroll down, click **Open Anyway** next to Repo Sync, and confirm.

You only need to do this once. After that, Repo Sync updates itself from the menu bar.

## What setup does

The first time you open it, Repo Sync walks you through setup:

- Offers to move the app into your Applications folder.
- Checks your Mac for git and GitHub's `gh` tool, signed in to GitHub, and shows what to run for anything missing (see GitHub access below).
- Lists your GitHub organizations so you can tick the ones to sync and pick a folder for each (`~/Code` by default). They can all share one folder.
- Lists the repos in the organizations you ticked so you can untick any you don't want. The rest are cloned for you.

From then on it keeps the default branch current on a schedule. It never deletes a repo folder, never clones over a folder that already exists, and a sync never touches a branch other than the default branch.

## What it never does

- It never changes your git or gh settings on its own. It only tells you what to run.
- It never clones a repo you didn't choose. Cloning starts only after you've looked through an organization's repos in Choose repos and pressed the button.
- It never deletes a repo folder, and it never stashes unless you ask.
- It never deletes a branch or a worktree folder unless you click. A branch with commits only on this Mac can go too, after it asks, and can be put back for 30 days. Nothing on GitHub is ever changed.
- It never pushes or commits. Local work only shows what's there.
- It never comments on, approves or merges a pull request. Pull requests only reads from GitHub.

## Organizations and folders

Settings has one row per organization, with a switch and a folder.

- An organization that's on has its repos synced. Several organizations can share a folder.
- Turning one on only syncs the repos already on your Mac. Cloning starts once you've looked through its repos in Choose repos and pressed the button. After that, new repos are cloned into its folder.
- **Other GitHub repos** keeps repos outside those organizations pulled in one folder, like personal repos and forks. They are never cloned.
- Changing an organization's folder offers to move its repos there. Nothing moves until you confirm, and it only moves repos on the same drive. Repos that can't move, or that you leave, stay where they are and keep syncing, and the organization's row offers to move them later.
- A first clone can be stopped from the menu. The repo being cloned is removed, and repos already cloned stay.
- If Repo Sync loses its record of which repos you deleted, it holds cloning for the affected organizations and says so in the menu. Looking through Choose repos again releases the hold.
- If you're no longer in an organization that clones, its row says so and offers Stop cloning. Repo Sync never stops it on its own.
- If GitHub hides an organization's repos behind single sign-on, or refuses git's login for it, its row says so and what to do. The menu and History show it too.

### Updating from an older version

The update keeps everything as it was until you choose: the same repos sync from the same folder and nothing moves. If you're in two or more organizations, Repo Sync shows the new choice once. Nothing changes until you press Continue, and Not now leaves it for Settings.

## When it waits

With no network, Repo Sync goes quiet instead of reporting errors. It retries on its own and catches up when the connection returns.

The same goes for a sync that loses GitHub partway or that your Mac sleeps through. The repos it couldn't reach keep what the last full sync said, and it tries again soon. A repo that alone couldn't reach GitHub gets a second try before it's listed. Scheduled syncs wait while your Mac is asleep, including the short wakes macOS makes on its own with the display off.

You can also hold scheduled syncs back yourself. Open the **...** menu and choose **Pause syncing**, then **For 1 hour**, **Until 8 AM tomorrow** or **Until I resume**. While paused, the menu item becomes **Resume syncing**, the line under the headline says when it ends, with a **Resume** button, and the cards in the menu bar icon are drawn faint. A pause survives a restart. When it ends, or when you resume, a sync that is due starts.

Two things wait on their own, and both are on by default after updating. Turn them off in Settings, under Schedule.

- **Wait in Low Power Mode** holds scheduled syncs until 24 hours after the last one that worked, so repos still sync once a day. The menu says "paused on low power".
- **Wait on hotspots** holds scheduled syncs while macOS marks the connection as an iPhone or iPad hotspot, or as Low Data Mode. The menu says "paused on a hotspot" or "paused on low data". A due sync starts a few seconds after the Mac joins another network. Some other phones' hotspots look like ordinary Wi-Fi to macOS, so Repo Sync can't tell and keeps syncing on them. Pause by hand there.

A hold stops scheduled syncs only. The Sync button, **Sync this repo**, and the sync that follows a change in Settings always run. A sync that is already running finishes.

## The window

**All repos** in the menu opens the Repo Sync window. The sidebar has a page for each thing to look at: All repos, Not pulled, Off main, Worktrees, Local work, Clean up, Pull requests, History and Settings. All repos lists each repo with its branch, how its last sync went and its last commit. Click a column to sort by it.

## When a repo stops syncing

A repo that fails is listed under **Not pulled** with the reason. After a day it also says since when. To hear about a new failure without opening the menu, turn on **Notify when a repo stops syncing** in Settings. It's off by default, and macOS asks for your permission the first time.

## Archived, renamed and moved repos

A repo archived on GitHub keeps syncing and says **Archived on GitHub** in All repos. An **Archived** page appears in the sidebar and lists the archived repos that still sync. Exclude one there to stop syncing it. The folder stays.

A repo renamed on GitHub keeps syncing under its old address, which GitHub redirects, and is never cloned a second time. Right-click it and choose **Use the new address** to point it at the new name. That is the only time Repo Sync changes a repo's git address, and it happens only when you click. The folder keeps its name.

A repo moved to an organization you haven't added keeps syncing and says where it went.

## Opening a repo

Right-click a repo or worktree to open it in Terminal, Finder, your editor, or on GitHub. Repo Sync finds the common editors installed on your Mac. If you have more than one, pick which in Settings under **Open repos in**.

## Syncing one repo

Right-click a repo and choose **Sync this repo** to pull just that one. In the menu it's on repos listed as failed, not pulled or off main. In the window it's on a repo's right-click menu. It follows the same rules as a scheduled sync, and the result line says what happened, such as "acme-web pulled 3 commits". It works while syncing is paused. It doesn't change the schedule or the last sync time. It isn't offered for excluded or deleted repos, worktrees, or several repos at once.

## Arrow keys and dragging

In the menu, the up and down arrows move through repos, worktrees, stashes and Show all rows. Return opens the highlighted repo or worktree in your chosen editor, or in Terminal when there is none, opens Restore for a stash, and expands a Show all row.

Drag a repo from the menu or the All repos window onto Terminal, an editor or a file dialog to hand it that folder. In the window, dragging from several selected repos carries all of them, and Shift-click selects a range. Dropping in Finder makes a copy, and a repo's folder is never moved.

## Updates

Repo Sync looks for a new version when it starts and then every hour. When one is waiting, the menu bar icon shows a small down arrow and you get one notification for that version. **Notify about new versions** in Settings turns the notification off, and **Check for updates** looks right away. Copies on 1.1.2 or older keep checking once a day until they update. After an update, a line above the footer says "Updated to 1.4.0" with a **What's new** link to that release. It stays until you open the link or close the line.

## Back to main

The menu lists every repo that's off its default branch. **Back to main** switches a repo's folder back to the default branch and pulls it, one repo at a time or all of them at once.

If a repo has uncommitted changes, Repo Sync asks before doing anything. You can stash them and move back, or leave the repo on its branch. It never stashes unless you say so.

Changes it stashed are listed under **Stashed** in the menu. **Restore** switches back to the branch and puts them back. If the branch has moved on or is gone, it restores them on a new branch from the commit you stashed on. You can also delete a stash you no longer need.

## Worktrees

A linked worktree is shown under its repo, never as a repo of its own. The Worktrees page in the window lists them with their folder and changes. From there you can open one in Terminal, remove one you're done with (its branch stays in the repo), and clear entries whose folders are gone. Remove refuses a folder with another worktree inside it, or with a separate repo inside it that holds work, and names it. When a repo moves to another folder, the worktrees inside it go along and git's links to the others are repaired.

## Clean up

The **Clean up** page lists finished branches and their worktree folders in three groups, with the reason on each row. The menu shows a row like "6 branches ready to clean up" for the rows that start ticked.

- **Ready to delete**: all of the branch's work is already on the default branch, or GitHub says its pull request was merged. Its folder, if any, has no changes and isn't locked.
- **Look first**: the branch may hold the only copy of some work, or Repo Sync couldn't tell, such as "2 commits only on this Mac". Click a row to see its newest commits, up to five. These rows are ticked one at a time.
- **In use**: can't be ticked, and the group starts closed. The row says why, such as "#420 is open" or "2 changed files".

A Ready row starts ticked when GitHub has answered about its pull requests and none is open, GitHub no longer has the branch or it was never pushed, and it last moved over a day ago. A branch still on GitHub, like `staging`, stays unticked, and so does one that only says "Same changes are on main".

Delete asks first when a folder would go, or when a branch has commits that aren't merged, including commits that exist only on this Mac. It also asks when a branch's folder is missing, because git's record of that folder goes too, and a folder you had only moved would stop working with git. A folder goes for good, with the files git ignores in it, such as `.env`. Commits you made while the folder was on no branch, and that no branch or tag has, go with it too. A folder that's still on commits like that isn't offered.

A folder with changed files is never removed here, and neither is one with another worktree inside it, or a separate repo that holds work found nowhere else. If a delete finds one of those inside, its row moves to Look first. Folders outside your chosen folders are read only when you ask, by ticking one or with the button on the Look first heading, because macOS may ask for access. Each item is read again right before it goes, and kept if it changed.

**Put branches back** on the result line, or right-click the branch in History, brings one back for 30 days. Before a branch goes, its last commit is saved under a hidden name in the same repo, so git's tidy-up can't drop it. If that fails, the branch stays. The first sync after 30 days removes the name. To do it by hand, list the saved names, then use the one printed for your branch:

```
git for-each-ref refs/repo-sync/deleted/
git branch fix/rate-limits refs/repo-sync/deleted/1797394971-6d61c28a/fix/rate-limits
```

That brings back the commits only, not the folder or what the branch tracked.

### Clean up limits

- A repo set to copy every ref from a remote can't have branches deleted here, because a fetch would erase the saved commit.
- git can stop partway through a folder, for example while a dev server writes to it. The result says some files are left and where.
- A pull request answer can be up to an hour old when a delete starts, and older if GitHub can't be reached.
- Edits hidden with `skip-worktree` or `assume-unchanged` count as changes here and on Worktrees, but not on Local work.

## Local work

The **Local work** page lists everything that exists only on this Mac, across every repo Repo Sync knows, including excluded ones. It's an inventory to check before you replace a laptop or delete a clone, not an alarm, so someone mid-task will usually see rows. It lists:

- Commits on a branch that no branch on GitHub has yet, as "3 commits not on GitHub".
- A branch that was never pushed, as "Never pushed, 5 commits".
- A branch whose GitHub branch is gone and that still has commits GitHub doesn't, as "3 commits not on GitHub. Its GitHub branch is gone." A branch GitHub recorded as merged isn't listed, and if you merged a pull request and then added more, only the commits after it count, as long as git still has the pull request's last commit in the clone. Otherwise the full count shows.
- Commits on a detached checkout that no branch or tag keeps, as "Detached, 2 commits no branch or tag keeps".
- Uncommitted files, including untracked ones, in a repo folder or in a worktree inside your chosen folders, as "2 uncommitted files". Ignored files aren't counted.
- Stashes, including the ones Repo Sync made, as "2 stashes".

The list is oldest first, so forgotten work is at the top and today's work is at the bottom. Age is how long it has sat: the branch's latest commit, the newest changed file, or the oldest stash. Each row gives a count, not the files or commits themselves. Right-click a row to open the repo in Terminal, Finder or your editor, or on GitHub.

Anything Repo Sync can't read is listed as "Couldn't check" at the top, with the reason, never skipped. A chosen folder that is missing or that macOS won't let it read gets a row too. The empty state, "Nothing only on this Mac", appears only when nothing was found and everything was read. The filter field matches repo and branch names.

The menu shows one quiet row, "3 branches have had work off GitHub for over a week" (or "1 branch has"), when at least one branch has had commits off GitHub for more than seven days. It opens the page. Uncommitted files and stashes never trigger it, it doesn't change the menu bar icon, and it stays for as long as the branch is parked with unpushed commits.

**Back to main** now says when the branch it's leaving has commits that aren't on GitHub, for example "feature/login-form has 3 commits that aren't on GitHub. They stay on that branch." Repos that move at once, with nothing to ask about, say it in the result line and in History. Back to main never moves or deletes those commits. If the count can't be read, the note is left out and the repo still moves.

Local work only reads. It runs no git command that writes, and it never pushes, commits, stashes or deletes anything.

### Local work limits

- Whether a deleted branch was merged is as of the last sync.
- A commit pushed to any remote counts as on GitHub, whether or not that remote is GitHub.
- Build output that isn't ignored counts as uncommitted files.
- Submodules and unpushed tags aren't looked at.
- A branch that tracks a remote other than `origin` can't be shown as merged, so it stays listed until it's pushed or deleted.
- While a rebase of a detached checkout is stopped partway, its "Detached" row counts both the original commits and the ones already replayed.

## Pull requests

The menu has two tabs, **Repos** and **Pull requests**, and always opens on Repos. The Pull requests tab counts what needs you and lists it in two groups:

- **Needs you**: someone asked for your review, someone requested changes on yours, its checks failed, it has a merge conflict, or it has new commits since your review.
- **Ready to merge**: yours, approved, with every check passed.

The rest of what's open is one line that opens the **Pull requests** page in the window, which lists everything: waiting, your teams' reviews, drafts and set aside too. **Set aside** hides a pull request from Needs you until it changes again.

Repo Sync checks GitHub every 3 minutes while your Mac is awake and online, with the same `gh` sign-in. It covers the organizations you sync and any account that owns a repo you've cloned. The menu bar icon never changes for pull requests.

You get one notification when something changes, never a reminder:

- Someone asks for your review, or asks again after you reviewed.
- On yours: it's ready to merge, someone requests changes or leaves a review, checks fail, it has a merge conflict, or someone else merges or closes it.
- New commits on one you reviewed, or someone else pushes to yours. These wait until the pushes have stopped for 10 minutes.

More than 3 at once come as one notification. The first check after setup, after turning this on, after adding an organization or after switching GitHub accounts is silent, so you don't hear about what was already there. **Watch my pull requests** in Settings turns all of it off, tabs included, and **Notify me when they change** turns off only the notifications.

## Build from source

Needs macOS 13 or later and Xcode or its command line tools. Build with Xcode 26 or later to get the Liquid Glass look; the build script uses /Applications/Xcode.app when it's there.

```bash
scripts/build-app.sh
open ~/Applications/Repo\ Sync.app
```

The first time it reads a folder in Desktop or Documents, macOS asks for permission. The build is signed ad hoc, so on another Mac you need the Open Anyway step from "Get the app" above.

## GitHub access

Repo Sync needs git and GitHub's `gh` tool, with `gh` signed in to GitHub. It borrows gh's login (`gh auth token`) each time it lists your organizations' repos or checks for updates, and keeps no token of its own. Cloning and syncing run plain git, so git needs a GitHub login too.

If something's missing, setup shows a checklist with the command to copy:

```bash
xcode-select --install   # git, through Apple's command line tools (setup has an Install git button)
brew install gh          # or download it from https://cli.github.com
gh auth login            # sign gh in to GitHub
gh auth setup-git        # let git use gh's login
```

Repo Sync never changes your git or gh setup on its own; it only tells you what to run. Background syncs never show a password prompt. If gh is later signed out or uninstalled, the panel says what's wrong and which command fixes it, and existing repos keep syncing as long as git can still reach GitHub.

## Command line

```bash
# sync once without the menu bar and print each repo's result
"~/Applications/Repo Sync.app/Contents/MacOS/RepoSync" --sync-once ~/Code
```

The log is at `~/Library/Logs/RepoSync.log`. **Open log** in the **...** menu opens it.

## Reporting a problem

**Copy diagnostics**, next to Open log in the **...** menu, copies a plain-text summary you can paste into an issue: versions of the app, macOS, git and gh, whether gh and git are signed in, your schedule and any pause or hold, counts of repos by state, and the reason for each failure. Repo, organization and branch names become labels like "repo 1" or "[name]", links become "[link]" and folder paths become "[path]". It has no log lines, account name or Mac name. Names are left out, but a git error can still carry an ordinary word from a folder or server name, so give it a glance before you post it.

## Trying changes safely

Running a build you're working on would use your real settings and repos. The sandbox gives it a throwaway folder, its own settings and a stand-in GitHub instead.

```bash
scripts/make-sandbox.sh ~/RepoSyncSandbox
scripts/build-app.sh --no-install && open -n ".build/Repo Sync.app" --args --sandbox ~/RepoSyncSandbox
```

`make-sandbox.sh` builds three organizations and a `Code` folder with a repo for each back to main, stash and worktree case. `api`, `web-app` and `docs-site` also have branches to try on Clean up, with their pull requests in each origin's `repo-sync-pulls.json`:

- `api`: `fix/rate-limits` was merged with a merge commit, and `feature/login-form` was squashed in by pull request 98. `fix/nav-focus` has a clean folder, `fix/env-config` a folder holding an ignored `.env`, and `fix/old-layout` a folder outside `Code`. `chore/cache-headers` was cut when the script ran, so it stays unticked for a day, and `staging` is still on GitHub.
- `web-app`: `spike/new-cache` has two commits never pushed and `spike/long-history` has twelve, for "and 7 more". `feature/offline` has a closed pull request and `feature/checkout-v2` an open one.
- `docs-site`: `fix/footer-links` has changes in its folder and `fix/search-box` a locked folder. `feature/previews` has another worktree inside its folder, and `feature/vendor-copy` a separate repo with unsaved work.

Filter by `docs-site` and the bar says how many ticked rows the filter hides. `--empty` leaves the folder empty so you can walk through setup, and `--legacy` seeds settings from 1.0.1 so you can try the update. A sandbox run never reads your settings, never reaches GitHub and never touches the installed app.
