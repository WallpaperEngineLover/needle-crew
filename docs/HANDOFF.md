# Handoff: NEEDLE CREW (2026-12-09 evening, after 1.0.8; 1.0.9 in test)

Read this first, then `docs/QA.md`, `CHANGELOG.md` and `dev/README.md`.

## What this is

NEEDLE CREW is a co-op mod for **Find The Needle** (Steam app 5160800, full game, Godot 4.7.2
custom build). It is a fork of **NEEDLE PARTY 1.3.1** by Luna and Lolfa (MIT). The upstream repo
`Luna7070/needle-party` was **archived on 2026-12-04**: no PRs or issues possible there.

- Repo: `github.com/Xerionty/needle-crew` (owner: Xerionty). Branch `main` =
  released code. Branch `guest-backups` = the backup feature on top of NEEDLE PARTY 1.3.1, kept for
  anyone continuing NEEDLE PARTY. No other branches should be left (see "Branches" below).
- **Current version: 1.0.8**, released 2026-12-09 (GitHub release `v1.0.8`, PR #13, assets
  `NeedleCrew-1.0.8.zip` and `NeedleParty-1.0.8-manual.zip`). 1.0.7 was PR #12, 1.0.6 PR #5.
  Versions cannot join each other: every player needs the same one.
- **Open PRs from the owner's built-in browser** (signed in as Xerionty), never through a session's
  GitHub API: that is the only way they carry no AI signature. The session may fill in the
  form; merging, deleting branches and publishing releases are the owner's clicks.
- Directory write-up: draft PR #470 on `cranebeaker/coop-anything` (branch `game/find-the-needle`
  of `Xerionty/coop-anything`). That repo's `AGENTS.md` rules apply.

## Owner's rules

- **No AI signature anywhere public**: no `Co-Authored-By`, no session links, no
  "generated with" lines in commits, PRs or release notes. Commit as
  `Xerionty <Xerionty@users.noreply.github.com>`, **author and committer** (a cherry-pick or rebase
  in a session sets the committer to the session's identity: set `GIT_COMMITTER_NAME/EMAIL`).
- Never touch the real install (`D:\SteamLibrary\steamapps\common\Find The Needle`) or real saves.
  Work in the test copy. Ask before installing, publishing or using accounts.
- A runtime API dump of the game contains its save key and service keys: never commit one.
- The owner pushes and publishes himself unless a session has GitHub access. Hand over a git
  bundle plus exact PowerShell commands. He has git but **no `gh`**: use the github.com web pages
  for PRs and releases (or `winget install GitHub.cli` if he wants it).

## Test setup on the owner's PC (`D:\FTN-coop-test`)

- `game\`: copy of the install, **EA V19.17** (synced 2026-12-06), with `steam_appid.txt`
  (5160800) so it starts itself, and the `[autoload] MPMod=...` line in `override.cfg`.
  `game\mods\needle_party\` is **exactly NEEDLE CREW 1.0.3** (all files match `main`), plus
  `mp_selftest.gd` = `dev/mp_belttest.gd`.
- Every test copy runs with its own `APPDATA` set by a .bat, so `user://` never points at real saves:
  - `run_duo.bat` starts `run_duo_host.bat` + `run_duo_guest.bat` (APPDATA `duo_appdata_host|guest`,
    `MP_SELFTEST=host|guest`, `MP_SYNC=duo_sync`). Host and guest run on one PC over 127.0.0.1.
  - `probe.bat`: one copy, `MP_PROBE=1`, APPDATA `appdata_probe` (dump in
    `appdata_probe\Godot\app_userdata\FindTheNeedle\mp_probe_dump.txt`; the V19.16 one is kept as
    `mp_probe_dump_v19_16.txt`). Method and constant lists per game class: the quickest way to see
    what the game's scripts offer (no source is available).
  - `run_test.bat`: older, for `appdata_host|guest` + `sync`.
- Whatever dev script should run goes into `game\mods\needle_party\mp_selftest.gd` (the mod loads
  it when `MP_SELFTEST` is set). Dev scripts live in this repo's `dev/`; versions tried in the test
  copy are in `kit\`.
- Each run writes `duo_sync\belt_<role>.txt` and the traces
  `duo_appdata_<role>\Godot\app_userdata\FindTheNeedle\mp_trace_<role>.log` and `logs\godot.log`.
  Before the next run, move them to `runs\<name>\` (results of the belt runs: `runs\belt1`
  ... `runs\belt12`; `belt9_bad` is the run where 15 straws became 148).
- A save with a real factory is in `save_in\slot_0.dat` (owner-provided copy). Tests that need a
  save copy it to `duo_appdata_*\Godot\app_userdata\FindTheNeedle\saves\slot_1.dat`.
- `rm` in the test folder is not allowed from the device shell: move old results to `runs\` instead.
  The device shell can't overwrite a file it hasn't read either: write new versions under a new
  name in `kit\` and `cp` them into `game\` from the device shell.
- First start of a fresh APPDATA on a new game build compiles shaders for minutes; a guest can time
  out on its first join. Run once to warm the cache, or reuse an APPDATA folder.
- Starting a run: double-click `run_duo.bat`. The 2026-12-07 session did that itself with computer
  use (File Explorer at "click" tier: no typing, so navigate This PC → Data (D:) → FTN-coop-test
  and double-click; the game windows stay masked, results are read from files). If the owner is
  using the PC at the time, ask him instead. A belt test run takes about 8 to 10 minutes. Both
  copies quit by themselves. `run_upd.bat`: one copy for the update-hint test (`dev/mp_updtest.gd`).
- Parse check without the game: Godot 4.7.2 Linux headless `--check-only --script`; compare the
  error set with upstream's, since the game's autoloads (SaveManager, GameState, Loading, Audio,
  Cfg, ...) are unknown outside the game. Warning "inferred from a Variant" counts as an error there.
  Works in the cloud session: `Godot_v4.7.2-stable_linux.x86_64.zip` from the godotengine/godot
  GitHub release, checked against its `SHA512-SUMS.txt`. Compare the error set of `git archive HEAD`
  with the working tree. Script errors of a real run are in its `godot.log` (grep
  `^ERROR\|SCRIPT ERROR`).

## Done in 1.0.3 (2026-12-06)

**Bug 1: a guest's hay on a belt vanished.** Two causes, both on the guest:
- A guest's straw is only tracked (`mp_strands._scan`) within `RANGE` (26 m) of another player.
  Untracked straws were never handed to the host at all.
- Tracked ones: `_on_body_left` waited one frame for `strand_load()` to rise, but a guest's belt
  only mirrors the host's, so it never rose (it is also a fraction, 0.2258, which `int()` made 0).
  Every straw was deleted.
- Fix (`mp_strands.gd`): the guest listens to every belt's `caught` signal (`BeltPath._live`,
  `_hook_belts`). `_on_belt_caught` notes the catch (`mp_caught` meta: belt, row seq, sid); as
  the straw leaves the tree `_caught_left` sends `_rx_straw_board` to the host and `_drop_row`
  takes the guest's own row off a frame later. **Never take the row off at the catch itself:**
  the straw was still in the tree and the belt caught it again and again (15 straws became 148
  boards).

**A second, older bug found on the way: a guest's stand sold hay twice.** The guest's own stand
now and then sold hay that reached it (its own rows, and the host's replayed rows too, also the
host's own hay), and the money reached the host as more money (`ADD_F` deltas). Fix
(`mp_machines.gd`, `_watch_guest_sales` / `_on_guest_stand_sold`): a hay sale (strands > 0) at a
guest's stand is taken back at once: money, money_earned, hay_sold, and `tables_sync._note_market()`
now and a frame later. Item sales (no strands) are not touched.

**Also:** no F11 bug hint in the panel header and public lobby text (`mp_i18n.gd`); no
absolute-path error at quit (`mp_props._restore_floor_cap`).

**Test:** `dev/mp_belttest.gd`, 4 rounds: the guest drops 15 straws on the stand's belt with the
host 28 m away; again with the host 5 m away; the host drops 15 (baseline); the guest drops 15 with
its belt replay off (`mp.set_belt_replay(false)`). Each side logs its own stand's sales (the
game's `sold` signal), what it took back, and the shared `hay_sold`. Pass: shared `hay_sold`
equals the host stand's sales after every round. Two clean runs in a row on 1.0.3.

## Done in 1.0.4 (2026-12-07)

**Update hint.** The check itself existed since NEEDLE PARTY (`mp.gd _check_for_update`, the
Latest release of `Xerionty/needle-crew`, asset `NeedleCrew-<v>.zip` and its `digest`; UPDATE NOW
in `mp_update.gd` downloads, checks sha256 and swaps the folder). It only showed one card at start,
often during loading. Now `remind_update()` shows "NEEDLE CREW x is out (you have y). F9, then
UPDATE NOW." when the check answers while the menu or world is up, and again on every arrival in
the main menu outside a session (at most every 10 min). Strings are English-only via `t_or`, like
the other update strings. A version mismatch at the hello now names plain versions
(`plain_version`) and who must update; a host is told when a newer guest was turned away.
Tested with `dev/mp_updtest.gd` (VERSION lowered to 1.0.2): card and button seen; the owner pressed
UPDATE NOW and it installed 1.0.3 into the test copy (restored to 1.0.4 afterwards).

**Bug 2 (sell stand on a guest) fixed.** What it really was: host part poses for the stand's sack
(`Sack/HaySack`) reached the guest from the middle of the host's sack animation at scale 0, and
`_hold_pins` held them; the guest's sack stayed invisible until its own stand happened to sell.
Rounds where the guest's own stand sold (taken back) looked fine, which is why it seemed random.
- `mp_machines.gd _own_sack_part`: on a guest, poses and pins skip the stand's `_sack` subtree;
  the guest's own stand code runs the sack.
- `_sale` now carries the host's running strand total and this sale's strands (`[6]`, `[7]`);
  `_grow_guest_sack` calls the stand's `_earn_notch` with the difference and `_refresh_price_board`.
- `mp_tables._refresh_stand_board`: the board is written again on the first market and when the
  market's `ever` lists change.
- Note: the probe vars `_sack_fill`, `_notches`, `_strand_bank` read 0 on the host too, and the
  board's `rows()` is empty on both: they do not show what is on screen. Use the pictures.
- The board looked the same on host and guest in every round; "SELL SOMETHING" stays on the host
  too until an item (not hay) is sold.

Test: `dev/mp_belttest.gd` now also logs the sack nodes and takes pictures of the stand and the
board on both sides per round. Two clean runs in a row (results in `docs/QA.md`).

## Done in 1.0.5 (2026-12-07)

`VERSION` was 1.0.5 (1.0.4 players are refused at the hello, as usual).
- **CREATE LOBBY** (`mp_i18n.gd`, 12 languages): `create_game`, `step_create`, `steam_ready`,
  `panel_help`, `steam_creating`, `steam_create_failed`, `steam_join_failed`, `steam_join_gone`,
  `game_created`, `create_first`. "Game" stays where it means the session played in
  (`left_game`, `host_closed`, `wait_title`, `players_head`). Also `docs/README.txt`.
- **Scroll bar spacing** (`mp_ui.gd _scroll_pad`): a ScrollContainer shrinks its child by the
  bar's width, so the content sat against the bar and the header line was cut off. The content of
  the panel, the friends list and the server list sits in a MarginContainer that keeps
  `SCROLL_GAP` (12 px) next to a visible bar; for the panel the bar and gap come out of the card's
  right margin (32), so the content width never changes. Godot's own `scrollbar_v_separation`
  exists in 4.7.2 but did nothing in a headless test (child stayed width - 8). The helper was
  checked headless: body 600 px wide and 32 px from the edge with and without the bar, gap 12.
- **Market after a taken-back sale** (`mp_tables.hold_market`): for 2.5 s after the guest takes a
  hay sale back, market rises are noted, not sent (`market_held` counts them). An item sale at the
  guest's stand ends the hold.
- **Popup of a taken-back sale** (`mp_machines._hide_taken_back_popup`): the popup whose tween is
  new since the last look is killed and its alpha set to 0; the game sets the colour when it starts
  a popup again. `guest_popups_hidden` counts them. The register sound still plays (no handle on it).
- `dev/mp_belttest.gd` logs both counters per round.
- **Piles on a guest's belt drawn tiny** (owner and a friend on 1.0.4, 2026-12-07). The
  row data was right on both sides (kind 1, strands 40: `dev/mp_piletest.gd` belt rounds), the
  drawing was not: `mp_belt_show._locals_for` scaled a pile's parts like a wad (`_scale_for`,
  0.39 for 40 strands) and drew the kind's three pile sizes on top of each other. A pile kind
  has `tuft_parts` = 3 (three sizes + a shadow); the game's `poses_for(kd, strands, 1.0, true)`
  gives each part its pose (the fitting size, the others at scale 0), and the game's picture is
  `Transform3D(rest) * pose` (`dev/mp_drawprobe.gd`: equal for every part at 10, 40, 120).
  `_tuft_locals` does that; `_scales` is now per kind and strands. Pictures alike on both sides.
- **Hay onto the other side's pile was not merged** (fork worst: the biggest loads). A copy of
  another player's pile is frozen, and the game's pile code leaves it alone (`takes_straw()`
  false, `LiveStrandManager._tuft_taking` null): the straws stayed loose beside it in clumps; on
  the host a guest's were see-through ghosts only, gone once the guest walked off (loose straw
  despawns far from the player). `mp_props._feed_piles` (every 0.5 s, piles within 40 m): our
  straws lying still within the pile's `reach()` + 0.45 m, up to 0.8 m above its foot, are taken.
  A guest sends them as `_rx_pile_feed(id, n, at)`; the host `add_strands` them (what the pile does
  not take, or all when it is gone, is spawned as loose hay there). The host the other way: it
  `host_take`s the guest's pile and adds them itself. Pile test: same piles and strands on both
  sides in every round, nothing loose (1.0.4: 30 loose straws in each of those rounds).
- New `@rpc` `_rx_pile_feed` in `mp.gd`: 1.0.4 and 1.0.5 must not meet (the version check refuses).
- Test runs of 2026-12-07 are in `D:\FTN-coop-test\runs\pile1..4_105`, `draw1..2`. Two of the
  owner's saves were copied (read only) to `save_in\owner_2026-12-07\` (`slot_0` = the old
  `save_in\slot_0.dat`; `slot_1` = the save from the session with a friend).
- Parse check: same error set as 1.0.4 (game-only names).
  To check in the belt test: the guest's `market rises held` > 0 in a round where its stand sold
  and no `rx market_sale` right after a round in `mp_trace_host.log`; the guest's stand pictures
  show no payout popup for its own taken-back sales; shared `hay_sold` still equals the host's sales.
  Panel: open it on a small window (or with a long friend list) and check the right edge.

## In progress: 1.0.6 (branch `fix/guest-fork-hay`, 2026-12-07, not released)

**A guest's pitchfork load on a belt was lost** (owner + a friend over Steam on 1.0.5: each
load onto a conveyor to the stand sold for about one strand).
- What it was: a load a fork has just let go of is still `protected` (meta of LiveStrandManager,
  set while a tool holds straw; also `tool_let_go`, `hold_until`). Such straws are not tracked by
  `_scan` (it skips protected), and `mp_strands._on_belt_caught` skipped untracked protected
  straws as if they were copies. So every straw of the load the guest's belt caught was dropped;
  the guest's own row of it was then wiped by the host's replay (now and then it reached the
  guest's stand first, which sold it and took it back: the "1 strand").
- Fix: copies are told apart by `mp_ghost`/`mp_gid` (visual only straws by
  `LiveStrandManager.META_LOCAL_VISUAL`), not by `protected`. No new @rpc; `VERSION` 1.0.6 as usual.
- What a fork dump does (`dev/mp_forktest.gd`, belt signals per frame): the belt catches only a
  few straws of a load (each `caught` straw leaves the tree at once and joins a pile row, `k1`,
  growing st1 -> st6..14); the rest glide (`tuft_glide`) into a pile beside the belt. Same on the
  host; those piles were already the same on both sides (1.0.5 pile sync). So a load sells 3 to 14
  strands for host and guest alike; the "pile row" theory of the 2026-12-07 fork handoff was not it.
- Tests: `runs\fork4_mid` (1.0.5, bug), `fork5_watch`, `fork6_conv2` and `fork7_conv0_fix` (fix),
  results in `docs/QA.md`. Save copy for the conveyor runs: `save_in\owner_2026-12-07\slot_1.dat`
  copied to `duo_appdata_host\...\saves\slot_1.dat` with `MP_FORK_SAVE=1` on the host (the
  runs of this session used a test copy that always loaded the save; set the variable in
  `run_duo_host.bat` for the repo version). The host's earlier `slot_1.dat` is back in place.
- `dev/mp_belttest.gd` on 1.0.6 passes (`runs\belt19_106`, see `docs/QA.md`). The test copy is the
  branch's mod with `mp_selftest.gd` = `dev/mp_belttest.gd`.
- Open question: in the owner's real trace the host got ~12 `rx straw_board` per load and still
  sold ~1 strand. Those were tracked straws (the protected ones never went over), which the host
  moves from its copy (`on_board` -> `host_take`). In the tests every boarded straw sold (also the
  one tracked straw in `fork5_watch`). Compare with the next real session's `mp_trace.log` on 1.0.6;
  the trace sits in the owner's AppData, which this session could not open.
  Also from that video: the guest's pile at the belt start that the host did not see. In every test
  the piles beside the belt matched on both sides; check it again over Steam relay.

## Done in 1.0.7 and 1.0.8 (2026-12-09)

1.0.7 (release `v1.0.7` on `17fb392`, PR #12): issue #8, belt rows taken off twice on a guest.
1.0.8 (PR #13; new `@rpc`, so 1.0.7 and 1.0.8 cannot meet):
- **#10, scanner drawer on a guest** (`mp_machines.gd`, "scanner drawer" section; new `@rpc`
  `_rx_bank_req` in `mp.gd` on the needle channel 3). `banked` (a `PackedInt32Array` of needle
  indices) only went host -> guest, so a guest's take came back with the next full field pass and
  could be taken again. The guest now watches each scanner's list (`_watch_banks`, from the game's
  own `builds.scanners`, every frame, before the host's fields), sends each take or put, and keeps
  it against the host's older word for up to `BANK_PEND_MS`. The host changes its list and says it
  back at once. Who holds the needle is still the needle claim in `mp_world`.
- **#6, host's Forcetron near another player** (`mp_props.gd _keep_near_players`). The 1.2.19
  floor-cap keep mark (`hold_until`) makes the Forcetron's `_keeps()` refuse an item. Items in
  reach of the host's active Forcetron get no mark and lose ours (`_kept`, only marks we set).
  The issue's lead (`prop_claim` bursts / guest ownership) was ruled out by the test.
- Tests: `dev/mp_drawertest.gd`, `dev/mp_magnettest.gd` (results in `docs/QA.md`, runs in
  `D:\FTN-coop-test\runs\drawer*`, `mag*`). The test copy is this working tree's mod with
  `mp_selftest.gd` = `dev/mp_drawertest.gd`; the files it replaced are in
  `kit\tc_backup_2026-12-09\`, every tried version in `kit\v107_mag\`.
- Not covered: a player's real put-back of a needle into the drawer (the test calls `rebank()`).

## In test: 1.0.9 (branch `fix/guest-bank-watch-cost`, 2026-12-09, not released, issue #14)

Report: belt items near a guest "stutter": a little, stand, jump, several times a second. A friend
(guest, i5-8600K + GTX 1060, ~45 fps in the owner's factory) sees it in every session; the owner as
guest on his own PC (115-145 fps) does not notice it. Solo with the mod: no stutter.

What it is NOT (ruled out, keep for the next session):
- Not a 1.0.7/1.0.8 regression: the owner tested 1.0.6 with the friend, same stutter. Nothing in
  1.0.7/1.0.8 touches a guest's belts while belt replay is on (`_restore` is the non-replay path).
- Not the network: late95 33-49 ms in minutes with the stutter; not the game build (27187539 since 12-06).
- Not the game's frame step setting (`settings.cfg [game] frame_step`): off on the friend's PC, no change.
- Log trap: Godot renames `godot.log` at the NEXT start, so `logs\godot<time>.log` holds the session
  BEFORE <time>. The "841 over budget" of the first 1.0.9 notes was a 1.0.6 session.
- `belt_replay_off=true` (guest's `mp_settings.cfg [mp]`): smoother, but items jitter at splitters
  (the guest's own splitters decide, the host's words pull them back). That is why replay exists.

Cause (measured, `dev/mp_lagtest.gd`, runs below): on a guest with replay the rows are DRAWN by the
replay table (`mp_belt_replay._drawn`: s0 + min(v x lead, room), lead stops at `until`). A belt's
words reach the guest in bursts (several in one frame, then none for ~100 ms), but each word let the
rows move only ~63 ms (`keep = cap + ST_SLACK - ago`, ST_SLACK 0.04). Of the rows the host has
moving near the guest, per frame: moving 21-28 %, past the word's window 57-71 %, at their room 8-15 %;
they stood 39-47 ms (p90 72-79) past the window before the next burst, then jumped.

Commits on the branch (on `main` 8ea36fc), all in 1.0.9 (no wire change since 1.0.9's first commit):
1. `mp_machines._watch_banks`: raw `banked` compare, 5.6 -> 0.04 ms a frame (bench). Not the stutter.
2. Host: a throttled near belt keeps its rows moving until its next word (`near_keep`).
3. This session:
   - Guest: `st_slack` 0.15 (was ST_SLACK 0.04): near rows go on 0.15 s past a word. Test (owner's
     factory, guest at 40 fps): moving 21 % -> 57 %, past window 71 % -> 18 %, nothing stood between
     words, rows drawn back 0.13 % -> 0.25 % of frames. 0.30 s gained nothing and ran ahead more.
   - Host: `_st_near_extra`: a near belt's free group gets the room the thing in front clears in one
     step (as `mp_belt_draw._step`). Host only.
   - Host: `st_near_chain` (rooms of close rows chained over the guest's window): no measurable gain
     in the test, OFF by default, kept for later.
   - Test switches: `st_ins_step` (rows go in one core step ahead): no gain, off.
   - Guest diagnostics in the `belt min` line: `reput_near behind over20cm mean_cm` (core rows put
     back near the player, how many behind the host's spot, mean offset). Every guest's core rows
     sit ~10 cm BEHIND the host's spot (fast guest too, 85-93 % behind). Not what is drawn (the table
     draws), so not the stutter; cause unknown (`st_ins_now`, `st_ins_step`, `st_defer` did not fix it).
   - `dev/mp_lagtest.gd`: guest lag test (below).
   Parse check: Godot 4.7.2 headless, `mp_belts.gd` / `mp_belt_draw.gd` clean with stubs for
   `BeltPath`, `BeltRecordPool`, `BeltRunBatch` (game classes), same as before the change.

Install state (owner's explicit request): the **real install**
`D:\SteamLibrary\steamapps\common\Find The Needle\mods\needle_party\` holds exactly this branch.
Earlier copies: `mods_backup\needle_party_1.0.6_before_1.0.9fix_2026-12-09\`, `mods_backup\mp_belts_before_lagfix.gd`.
The friend got `NEEDLE CREW 1.0.9 test3.zip` (the 1.0.9 installer zip with this branch's mod folder; its
install.bat also removes `belt_replay_off` from the guest's `mp_settings.cfg`). Versions match.
The friend's `settings.cfg` may still have `frame_step=false` from the test (harmless; `frame step ON
(back to normal).bat` sets it back).

Pass (not done yet, issue #14; the PR closes it with `Fixes #14`): a session with the friend as guest, video of his screen at the busy belts: items
glide; his `mp_trace.log` `belt min` lines: `snapped` well under 20 %. Then PR, release 1.0.9.
If it still stutters: the drawn-frame measure in `mp_lagtest.gd` (stood %) stayed ~80 % in every
variant, also with the fix: either it counts queues that also stand on the host (likely), or the
near belts are drawn from somewhere else than the table. Check `mp_belt_show._judge` / F_SEEN for near
belts and measure the host's own drawn rows the same way for a baseline.

### The guest lag test (`dev/mp_lagtest.gd`)

Two copies on the owner's PC over 127.0.0.1 (`run_duo.bat`; `mp_selftest.gd` = this script). The
host loads save slot 1 (`duo_appdata_host\...\saves\slot_1.dat` = the owner's `slot_0.dat` of
2026-12-09, also in `save_in\owner_2026-12-09\`; the older copy is `slot_1.dat.before_lagtest`). The
guest stands at (12, 2, -41), the busiest spot (~600 rows within 12 m), and runs ROUNDS of 40 s, each
with `mp_belts` test switches and an optional fps cap. Out: `duo_sync\lag_guest.txt` (`WHY` = why the
table's rows stand, `ROUND` = drawn-row steps + core counters). ~5 min. Both copies quit by themselves.
- Both test copies' `settings.cfg` now match the owner's belt settings (`belt_cap=5000`,
  `belt_decay=false`, `scrap_decay=false`); the game default was 1000 / on.
- The guest freezes for seconds while compiling shaders right after joining; ENet's default timeout
  dropped the link twice (runs lag3, lag4). The script now sets long ENet timeouts on both sides,
  stops cleanly when the host is gone, and the host gives up 60 s after the guest left.
- A crash report window at the next start is the previous run's crash: close it, the run goes on.
- Runs: `runs\lag1` (core drift per switch; drawn measure broken), `lag2` (drawn measure, switches),
  `lag3_crash`, `lag4_disconnect`, `lag5_why` (the cause), `lag6_slack` (slack 40/150/300 ms),
  and the last run (fix check) still in `duo_sync` / `duo_appdata_*`.

## Open

### Smaller items
- When two straws merge into a tuft on the guest before reaching the belt, the tuft is not
  handed over (2 of 15 in a round). Small loss. Not found from the code alone: the tuft is a
  prop (`mp_props._on_added` registers it at once, `_on_belt_caught` / `_hand_rider` hand it over
  on the same reliable channel as its add). Needs the belt-test traces (`item ev=...` lines for
  `kind=hay_wad`, `mp_trace_guest.log`) to see where it stops.
- The guest's stand still plays its register sound for a sale that is taken back.
- `mp_strands.gd` still has the fallback for the stand's belt without a catch (`_belt_check`,
  `BELT_WAIT_MS`); in the tests every straw came through `caught`. Kept on purpose in 1.0.5: it is
  the only path for a straw that leaves without a catch, and removing it untested could lose hay.
  `DIAG` is already false.
- Not tested yet: two PCs over Steam relay beyond the 2026-12-06 session with a friend (the
  owner tests that next), more than two players, long sessions.

## Release recipe (what 1.0.3 and 1.0.4 did)

1. Bump `const VERSION` in `mods/needle_party/mp.gd` and the top `CHANGELOG.md` entry.
2. Zip like `scripts/build_release.ps1`: `NeedleCrew-<v>.zip` (mods, installer\install.ps1,
   install.bat, uninstall.bat, LICENSE.txt, README.txt from docs) and `NeedleParty-<v>-manual.zip`
   (no scripts, its own README). Keep CRLF line endings and the BOM on `install.ps1`. Never ship
   `mp_selftest*`, `mp_probe*`, `mp_report*`, `mp_control*`, `mp_logs*`, `rig.dat`, `native\` or
   binaries. Compare the file list with the previous release zip.
   1.0.4's zips were built in the cloud session with Python (same names, order and bytes as the
   1.0.3 zips except the changed files; the manual README is 1.0.3's with the version swapped).
3. Owner: push the branch, open the PR on github.com, merge, then Releases → Draft a new release,
   tag `v<v>` on `main`, upload both zips. The mod's update check looks at the Latest release.
