Fixes #3017, problems 1 and 2. Problem 3 is untouched — see the last section.

**Describe what the proposed change does**

- A nurse can be dispatched to a patient who is **walking**, not only one sitting,
  queuing or waiting for a room.
- A nurse aims to **meet** a walking patient further along their route and waits
  there if they get there first, instead of walking to a square the patient has
  already left.
- A nurse who is closing on a patient from behind, or passing them head-on,
  **cuts the walk short** the moment they come into reach.
- The vaccine is administered **on contact**, with the nurse's pause afterwards,
  which is the order the original uses.
- Any nurse in the hospital may answer a vaccination call, **at any distance**.
- A nurse with marked patients waiting goes to **those patients** rather than to
  the nearest room.
- A room needing one doctor gets **one** doctor. An earlier commit on this branch
  introduced a regression where every free doctor converged on it; see
  [A regression this branch introduced, and its fix](#a-regression-this-branch-introduced-and-its-fix).

---

## Scope: this branch carries several separate pieces of work

Commits are named by **subject**, not by hash — this branch has been rebased and
squashed, and hashes went stale every time.

The commit this change is *not* sits on four earlier commits:

| Commit subject | What it fixes |
| --- | --- |
| Two pre-existing call-dispatcher bugs, neither caused by this issue | An already-vaccinated patient could be vaccinated a second time; **and** a crash when a call-checkpoint action carried no call |
| Keep a call assigned while the staff member walks to the room | A regression from the above: a crowd of doctors to one room |
| Send a nurse to a marked patient before an ordinary room | Vaccination losing to the nearest room |

The first carries **two** separate defects, which is why it reads as one row.

The two most recent are described in full below, because both were found by playing
the game during review of this branch.

Neither of the first two defects was caused by this issue; both were found while
testing it. If a smaller review is preferred, this change stands on its own without
them — with one caveat, in [Savegame compatibility](#savegame-compatibility) below.

**Keep a call assigned while the staff member walks to the room** is worth flagging
specifically, because it *modifies* the first commit rather than sitting beside it.
That commit swapped two lines of `sendStaffToRoom` to fix a crash, and in doing so
introduced a worse bug. The replacement keeps the crash fix and discards only the
reordering, so applying it without the first commit present would reintroduce the
crash.

---

## The interesting part: a nurse and a patient move at the same speed

The obvious fix is to let a nurse be dispatched to a walking patient. That alone
does not work, and the reason is worth stating because it shaped everything else.

A nurse and a patient walk at the same speed — both use the same step timing in
`humanoid_actions/walk.lua`. So a nurse chasing a patient from behind never
closes the gap, and one walking to where the patient *currently is* arrives to
find the square empty.

The original instead ends up in the **same square** as the patient, having
deliberately gone there first. So the nurse's target is chosen further along the
patient's remaining route. Two complementary mechanisms do this:

### 1. Intercept ahead and wait

`Epidemic:_getVaccinationInterceptTile` picks a tile on the patient's remaining
route that the nurse can reach **strictly before** the patient, and among those
picks the one with the **largest head start**, being least sensitive to the
timings being slightly out. The nurse waits there, and the wait is carried on the
`VaccinateAction` as `wait_ticks` so the patient cannot drift past.

This covers routes that cross, and cases where a shortcut gets the nurse there
first.

### 2. A per-tile reach check while walking

`WalkAction:setOnTileStep` is called from `action_walk_tick` after each tile and
on arrival. When the patient comes into reach, the nurse cuts the walk short with
`WalkAction:truncatePath()`, so the queued vaccination starts there and then.

This covers closing from behind and passing head-on, and it works at **any**
speed, because it reacts to actually coming into reach rather than to predicting
it.

`on_next_tile_set` could not be used for the callback: `navigateDoor` takes it
over. `truncatePath()` deliberately does not unreserve doors or touch room state,
which is what separates it from an interrupt; `action_walk_interrupt` now calls
it, so the truncation logic exists in one place.

### Why the strategy is expressed in ticks

`Staff:updateSpeed` (`staff.lua:365-374`) sets fast/slow/normal from **rank and
fatigue**, not from skill. In `walk.lua` only "fast" changes anything, halving
the ticks per tile. So a nurse is either patient-speed or exactly double it, and
a tired consultant drops back to patient-speed.

That is why the arithmetic is in ticks and never branches on speed:

- the patient reaches a tile `i` steps ahead after `i * patient_tile_time` ticks,
- the nurse reaches it after `nurse_steps * nurse_tile_time` ticks.

`WalkAction.tileTime()` is the single source of those figures, and
`action_walk_raw` now uses it too, so the reasoning cannot drift from the walk.

### The first attempt at this was wrong, and in-game testing caught it

The first version compared **tile counts** and picked the tile minimising
`math.abs(nurse_steps - patient_steps)`, aiming for simultaneous arrival. It never
worked. For a nurse behind a patient on a straight route the two sides move at
the same rate, so the gap is **constant** for every candidate tile:

| Tile ahead | Patient steps | Nurse steps | Gap |
| --- | --- | --- | --- |
| +1 | 1 | 4 | 3 |
| +2 | 2 | 5 | 3 |
| +3 | 3 | 6 | 3 |

`gap < smallest_gap` never fires again after the first candidate, so the nurse
always targeted the tile the patient entered *next*, four tiles away. She arrived
roughly 24 ticks late, the patient was three tiles past, and the vaccination was
abandoned every time. In game this looked like nurses approaching patients and
nothing happening, with no charge on the expenses screen.

Two things were wrong: it compared tiles rather than time, and it aimed for
*simultaneous* arrival when the nurse needs to arrive **first** and wait.

### One case that is geometry, not a bug

A **patient-speed** nurse cannot catch a patient walking away down a straight
route — the distance never closes. No tile qualifies, `nil` is returned, and the
nurse falls back on walking up to the patient, which succeeds once their walk ends
at a bench or a queue. A rested consultant, who is "fast", overtakes instead.

## Decisions taken

### The patient must not be interrupted

The original vaccinates a walking patient without changing anything the patient
does. The patient's `WalkAction` is therefore never flagged
`walking_to_vaccinate` — that flag stays on the nurse. `humanoid_actions/walk.lua`
calls `interruptVaccinationActions` for any walk carrying it, so putting it on
the patient would have broken exactly this.

### Vaccinate on contact, then pause

The old code queued the nurse's five-tick idle with the vaccination attached as
an `afterUse` callback, so the vaccination happened **after** the pause and
re-checked that the patient was still adjacent, abandoning it otherwise. A walking
patient always drifts, so this always failed.

The vaccination now commits immediately on contact and the idle follows as a pure
stand-still beat with no re-check. Queue order is preserved (`idle`,
`checkpoint`, `answer`), so the dispatcher call still completes the same way.
`perform_vaccination` and its `action_perform_vaccination` persistable marker
were removed as they became unused; nothing references either.

### One reachability rule, not two

The rule applied mid-walk needed to be the same one applied on arrival, or the
two would drift. It is exposed as `VaccinateAction.isInReach` so that
`epidemic.lua` and `vaccinate.lua` share a single copy. The rule itself was
widened from strictly-adjacent to `x_diff + y_diff <= 1`, matching the observed
same-square behaviour; humanoids do not block each other, so the patient walks
*into* the nurse's square rather than being held up by it.

### The targetable test moved onto `Patient`

`epidemic.lua` had a local `is_static` gating who could be vaccinated. It is now
`Patient:canBeTargetedForVaccination()`, because `Epidemic`'s constructor cannot
be built in a test environment and a local function cannot be reached at all.
Moving it made the change testable; it did not otherwise alter the logic.

### The five-tile radius was redundant

`verifyStaffForVaccination` limited a nurse to within five tiles, tested per axis,
so an 11x11 square rather than a circle. Removing it is safe because it was never
choosing between nurses: `getPriorityForVaccination` already scores by path
distance and penalises unreachable nurses by `+10000`. A distant nurse was
therefore never the one that would have been picked unless no nearer nurse existed
— which is precisely the case the radius suppressed. It left marked patients
unattended for the rest of the epidemic whenever no nurse happened to be nearby.

### Re-approach rather than give up

When a nurse and a patient walk towards each other they pass each other on the
way, and the nurse arrives at the square the patient already left.
`Epidemic:reapproachVaccinationPatient` aims again from where the nurse now
stands. This is a mitigation on top of the per-tile check rather than a
deterministic fix, since the check still happens on arrival.

It bails out when `patient:getRoom()` is set, so a chase ends when the patient
enters a ward — the original does not vaccinate inside a room either. The guard
is on the **patient's** room only; a nurse merely passing *through* a room while
pathing would transiently be "in" one, and bailing there would drop a chase she
could still win.

---

## A defect this change introduced, and its fix

Found in game during testing, and worth calling out plainly because it is a
regression from the change above rather than a pre-existing bug.

A patient was treated, walked out of the hospital, and a nurse followed them off
the premises.

The old `is_static` returned false for a `walk` action, so a patient on their way
out was never a call target at all. Making walking patients targetable is the
whole point of this change, and it necessarily also made a *walking, cured*
patient targetable. `is_static` had been doing two jobs: rejecting patients who
were moving, and — by accident — rejecting patients who were leaving.

Two things kept the chase going:

- `Epidemic:checkPatientsForRemoval` only drops a `going_home` patient when a
  cover-up is **not** running (`not self.coverup_selected and ...`). That guard
  is deliberate and is left alone: it keeps patients who leave during a cover-up
  counting towards the epidemic outcome, so the player cannot win by letting them
  walk out. It is a scoring decision.
- `Patient:goHome` dropped the vaccination call **once**, at that moment, but left
  `marked_for_vaccination` set. `markedPatientsCallForVaccination` runs on every
  epidemic tick and rebuilt the call, so the chase restarted and repeated.

The layering point: the epidemic's patient list is a **scoring** concern and
should stay as it is; vaccination targeting is a **gameplay** concern and belongs
in the patient layer. So the fix is `Patient:clearVaccinationMark()`, called from
`goHome` for every reason a patient leaves. `canBeTargetedForVaccination`
additionally refuses outright when `going_home`, `going_to_die` or `dead`, so that
a player re-marking a leaving patient with the vaccinator tool cannot restart it.

---

## A regression this branch introduced, and its fix

Found by playing the game during review of this branch, and worth calling out
plainly: `crowd-fix` repairs a bug that **this branch's own `pre-existing-bugs` created**.
It is not a pre-existing bug and not caused by the vaccination work.

A room needing one doctor got a **crowd of free doctors** converging on it. When
several rooms had patients queued, they all converged on a single room. `master`
is clean.

`pre-existing-bugs` swapped two lines of `sendStaffToRoom` so the checkpoint would capture
`on_call` before `setNextAction` could clear it:

```lua
CallsDispatcher.queueCallCheckpointAction(staff, staffActionInterruptHandler)
staff:setNextAction(room:createEnterAction(staff))
```

The capture is necessary. The **reorder is not**, and it breaks the queue.
`queueAction` appends to the end of the queue, while `setNextAction` replaces the
first slot that is not `must_happen` and removes everything after it — and a
checkpoint only becomes `must_happen` once it *starts*. So the checkpoint queued
on the first line is never protected: the `setNextAction` on the second line
removes it and runs its `on_remove`, which is `staffActionInterruptHandler`.

That handler clears `call.assigned` and `humanoid.on_call`. The call is
**unassigned rather than dropped**, so it stays in `call_queue`, and `answerCall`
will then hand it to any idle doctor who happens to look. Each of them walks to
the same room. That is the crowd.

The fix keeps `master`'s queue order **and** `pre-existing-bugs`'s capture, and does both
in one sequence instead of trading one for the other:

```lua
local call = staff.on_call
staff:setNextAction(room:createEnterAction(staff))
CallsDispatcher.queueCallCheckpointAction(staff,
    CallsDispatcher.staffActionInterruptHandler, call)
```

`queueCallCheckpointAction` takes an optional third argument for the call and
falls back to reading `humanoid.on_call`, so **no other caller changes**.

### The re-request inside that handler is a red herring

Worth stating because it looks like the culprit and it cost two wasted attempts:
the `callForStaff` inside `staffActionInterruptHandler` is a **no-op**. It reaches
`enqueue`, which returns early because the key `Doctor1` is already queued, so it
never created a second call. The line is guilty of unassigning the call, but its
re-request did nothing at all — which is why removing it, the obvious first move,
changed no behaviour and was confirmed in game not to.

`Room:getMissingStaff` also still reports the room one doctor short throughout,
because it only counts staff already inside the room and cannot see one walking
there. That is a symptom of the unassigned call, not the cause of the crowd.

---

## Vaccination was losing to the nearest room

`priority-bias`, also found by playing the game. `getPriorityForVaccination` and
`getPriorityForRoom` are both scored on path distance, so without a bias the
nearest room always won and a marked patient was only vaccinated when no room
happened to be closer.

The bias is `-10000`, chosen to sit above every ordinary room adjustment and
below the ones meant to trump anything:

| Score | Source | Still outranks a marked patient? |
| --- | --- | --- |
| at worst `-40` | `-(5 * queue length) - (40 * fatigue) - 50`, bounded since fatigue is a 0..1 fraction | yes |
| `-200000` | `door.queue:hasEmergencyPatient()` | **no — emergency wins** |
| `-100000` | room needs a Researcher, Psychiatrist or Surgeon | **no — specialist wins** |

So a marked patient does not make a nurse walk past an emergency or a
specialist-only room, which is the intent of those two adjustments and is
preserved deliberately.

Additive: only a starting score changes, and no existing path is modified.

---

## Savegame compatibility

**`SAVEGAME_VERSION` 269 → 270.**

> **Renumbered after a rebase.** This was originally written as `267 → 268`.
> Upstream took 268 → 269 for patient-cost inflation while the branch was in
> progress, so the bump is now `269 → 270` and both migration guards moved with
> it. Worth flagging to a reviewer specifically: a `SAVEGAME_VERSION` bump whose
> literal guards do **not** move with it silently skips every save in between.

Auditing every persisted thing this change touches, two needed a migration:

| Change | Persisted? | Migration |
| --- | --- | --- |
| `goHome` clears the mark | new behaviour, but a patient already part-way out does not go through `goHome` again | **yes** |
| removed permanent `action_perform_vaccination` | **yes** — an `IdleAction.after_use` reference | **yes** |
| `VaccinateAction.wait_ticks` | new field | no — read as `if wait_ticks and wait_ticks > 0` |
| `WalkAction.on_tile_step` | new field | no — nil-guarded at both call sites |
| `permanent"vacc_adjacent_square"` split from its definition | key unchanged | no — existing references still resolve |

`action_perform_vaccination` is the only persistable removed and
`vacc_adjacent_square` the only key touched; both verified against the diff.
Bumping forward rejects nothing: `checkCompatibility` accepts
`app_version >= save_version`, and `getReleaseData` substitutes a version for
anything not in `release_table` (which already stops at 0.70.1 = 254).

### A missing permanent resolves to nil, silently

`persist_lua.cpp` reads a persisted reference as `permanents[name]`, a plain
`lua_gettable`, and `idle.lua:62` guards `if action.after_use then`. So an old
save does not crash — it loses the vaccination quietly.

The consequence is worse than a lost vaccination. The old code stood the nurse
still and ran the vaccine *after* the pause, so a save taken during that pause
leaves the patient still marked, the nurse still holding `reserved_for`, and no
`vaccinate` action left in her queue. `markedPatientsCallForVaccination` skips any
patient with `reserved_for` set, and `dropFromQueue` does **not** clear
`reserved_for`. So the patient could never be vaccinated again for the rest of
the game, and a nurse stayed reserved for them.

### The two migrations

Both are version-guarded and follow the shape of the existing version 66
migration in `World:afterLoad`, which repairs the same broken invariant for
objects in a staff room and `gameLog`s what it released.

- **`Patient:afterLoad`, `old < 270`** — takes the mark off a patient who is
  `going_home`.
- **`Epidemic:afterLoad`, `old < 270`** — releases any reservation held by a nurse
  with no pending `VaccinateAction` for that patient, and `gameLog`s it. Only the
  patient and the reserving nurse are touched, so a nurse merely passing through a
  room while pathing is left alone.

### The dependency on *Two pre-existing call-dispatcher bugs*

`Epidemic:afterLoad` is the one part of this that is **not** purely additive. It
repairs state left behind by the removed callback. If the earlier bug-fix commits
are split off entirely, a save taken during that pause on the old code would still
soft-lock that one patient — a narrow five-tick window, but real. Everything else
in this change is unaffected by their absence.

`crowd-fix` adds a second such dependency, in the other direction: it modifies
`pre-existing-bugs`, so applying it without `pre-existing-bugs` present would reintroduce the
nil-checkpoint crash.

---

## Test coverage of `epidemic.lua`

An earlier draft of this description claimed the file **cannot** be loaded by the
test runner because it pulls in the whole world. **That was wrong**, and it was
checked rather than assumed: `require("epidemic")` succeeds under busted. Its only
load-time dependency is `corsixth.require("announcer")`, which the harness aliases
to plain `require`.

`spec/epidemic_spec.lua` now covers the interception arithmetic, the tile
selection, the re-approach and the version 270 migration:

- **`_getVaccinationInterceptTile`** - that a fast nurse gets a tile to go on
  ahead to; that a **patient-speed nurse gets nothing, because the gap never
  closes** (that is geometry, not a defect); that the tile with the **largest head
  start** is chosen rather than the nearest; that unreachable tiles are skipped
  rather than treated as distance zero; and that the eight-tile lookahead holds.
- **`getBestVaccinationTile`** - the tile in front of a bench for all four
  directions; that a non-bench object falls through to the general finder; that
  the nearest reachable adjacent tile wins; and that an intercept tile beats the
  patient's current square.
- **`reapproachVaccinationPatient`** - that it gives up when the patient is inside
  a room, and queues nothing when it does; that it gives up when there is nowhere
  to stand; that it queues a walk followed by the vaccination otherwise; and that
  the walk carries the reach check.
- **The walk's tile-step callback** - reached through the walk that
  `reapproachVaccinationPatient` queues, since `watchForVaccinationPatient` is
  module-local. That it cuts the walk short on contact, and does nothing when the
  patient is out of reach, already vaccinated, has entered a room, or the nurse is
  no longer on a call.
- **The version 270 migration** - that it releases a stranded reservation, and
  leaves alone a reservation with a vaccination still queued, an unmarked patient,
  a current-version save, and a `reserved_for` that is not a nurse. Plus that the
  two older migrations still apply.

Against `master` the spec gives **8 pass / 2 fail / 15 error**. The failures are
the strong form, where the baseline loads and violates the assertion. The 8 that
pass are guard cases asserting behaviour `master` already had.

### What this coverage does *not* establish

It exercises the decision logic against stubs. It does **not** show that a nurse
visually intercepts a walking patient in the game - that remains in-game evidence
only. And the load-order chain these specs depend on is brittle: each file
subclasses the one before it, so a require placed wrongly fails with
`Superclass not defined` rather than anything informative.

The version 270 migration still infers "the vaccination was lost" from the absence
of a pending action rather than from anything the save records. It is deliberately
one-directional - it only ever *clears* a reservation, never sets one - so a false
positive costs a redundant re-dispatch rather than a stuck patient.


`humanoid_actions/vaccinate.lua` **does** load and is covered. Two things were
needed to get at it:

- `is_in_adjacent_square` was defined as `local x = permanent"key"(function ...)`,
  and the harness replaces `permanent` with a stub returning a placeholder table,
  so the rule was uncallable. Splitting the definition from the registration —
  `permanent"vacc_adjacent_square"(is_in_adjacent_square)` — is behaviourally
  identical in the real runtime, since `permanent` with one argument registers and
  returns it.
- The rule returns **nothing** rather than `false` when the squares are too far
  apart. In the last argument position Lua truncates such a call to zero values,
  so `assert.is_falsy(rule(a, b))` fails with "got: 0 arguments". The spec routes
  the result through a local.

There was no test coverage for nurses, vaccination or epidemics in the project
before this change.

---

## Problem 3 on the issue is deliberately out of scope

The issue also reports that idle nurses stay in their rooms instead of becoming
available. **This is not addressed here**, by decision rather than oversight.

It limits the radius removal, but **not for the reason stated in an earlier
draft of this description.** That draft said `verifyStaffForVaccination` rejects
a nurse who is in a room, which is true but is not the operative blocker. Two
things actually stop a ward nurse from picking up a vaccination call:

1. `meander.lua:33` guards the whole answer-call branch on `and not room`, so a
   nurse in a ward never reaches `answerCall` at all. She is not disqualified —
   she simply never looks.
2. `callNurseForVaccination` parks the call straight into `call_queue` and never
   calls `findSuitableStaff`, unlike `callForStaffEachRoom` which routes through
   `enqueue`. So a vaccination call is never proactively offered to anybody. The
   only staff who can pick one up are those who independently run `answerCall`,
   which happens from `MeanderAction`, from `AnswerCallAction`, and from the
   day-end sweep in `PlayerHospital:onEndDay`.

Removing the `getRoom()` clause from `verifyStaffForVaccination` on its own would
therefore change nothing. For contrast, `verifyStaffForRoom` lets a staff member
be pre-empted out of a different room by default, gated on the
`staff_allowed_to_move` policy, and `getPriorityForRoom` merely applies a −50
demerit for being in a room rather than excluding them.

Problem 3 is left as separate work.

## Validation

| Check | Result |
| --- | --- |
| `busted spec/entities/humanoids/patient_spec.lua` | **20 pass / 0 fail** (new) |
| `busted spec/humanoid_actions/walk_spec.lua` | **6 pass / 0 fail** (new) |
| `busted spec/humanoid_actions/vaccinate_spec.lua` | **8 pass / 0 fail** (new) |
| `busted spec/epidemic_spec.lua` | **26 pass / 0 fail** (new) |
| `busted spec/calls_dispatcher_spec.lua` | **18 pass / 0 fail** (6 new) |
| `busted spec/room_staff_call_spec.lua` | **5 pass / 0 fail** (new) |
| `busted`, full suite | **200 pass / 0 fail** |
| same on clean `master` | 117 pass / 0 fail |
| `luacheck --quiet --codes CorsixTH/Lua CorsixTH/Luatest` | **0 warnings / 0 errors**, 323 files (master: 317) |
| `tools/preflight.sh` | **5 passed, 0 failed** |
| `git diff --check` | clean |

The suite is green because upstream PR #3578 landed on 2026-10-06 and pinned the
RNG in `vip_spec`. Before that, `vip_spec` failed intermittently against an
unseeded `math.random`; the flake was not caused by this branch and no vip file
appears in the diff.

Each guard was checked to have regression value by removing it and confirming the
failure, then restoring:

| Removed | Result |
| --- | --- |
| walking patients can be targeted | 2 failures |
| the five-tile radius | 1 failure |
| the `sendStaffToRoom` ordering | 1 failure |
| `WalkAction.tileTime` ignoring speed | 1 failure |
| `WalkAction:truncatePath` truncating wrongly | 1 failure |
| same-square reverted to strictly adjacent | 3 failures |
| the `wait_ticks` field | 1 failure |
| `clearVaccinationMark` keeping the mark | 4 failures |
| the `going_home`/`going_to_die`/`dead` guard | 3 failures |
| `goHome` no longer clearing the mark | 1 failure |
| the whole `old < 270` patient migration | 1 failure |
| that migration off by one (`old < 267`) | 1 failure |
| its `going_home` guard | 1 failure |

For the two newest commits, the two halves of `crowd-fix`'s fix were separated to
confirm each is load-bearing:

| Change | Result against `room_staff_call_spec.lua` |
| --- | --- |
| revert to `pre-existing-bugs`'s order (checkpoint queued first) | **0 pass / 5 fail** |
| keep the order, drop the pre-read of the call | **1 fail** — the case `pre-existing-bugs` fixed |
| both in place | **5 pass / 0 fail** |

`spec/room_staff_call_spec.lua` was also run against **`master`'s**
`calls_dispatcher.lua`: 4 of its 5 tests pass, and the one that fails is the test
asserting `pre-existing-bugs`'s crash fix, which `master` does not have. That is the
expected split — `master`'s ordering satisfies the crowd tests, and lacks only
the nil-call capture. `spec/calls_dispatcher_spec.lua` against `master`: 9 of 18
fail, which is the priority bias being absent.

In game, on the 0.68.0 epidemic savegames: walking patients are vaccinated,
nurses cross the hospital for a marked patient, a nurse whose patient enters a
room releases the call and the icon updates, picking a nurse up after a
vaccination no longer causes a second one, the nil-checkpoint crash is gone, and a
cured patient is no longer chased out of the hospital. After `crowd-fix` and
`priority-bias`: a room needing one doctor gets **one** doctor, and a nurse with a
marked patient goes to the patient rather than the room.

**Not tested in game:** the multi-room case behind the crowd. A patient occupies
one room in this game, so several rooms with queued patients at once cannot be
arranged, and that case is covered by the spec only. Also not re-tested since the
radius removal or the crash fix.

Not run: no C++ changed, so no build, no `ctest`, no `clang-format` and no
`clang-tidy`. Only Lua 5.4 was available locally.

**Not run: a load test against a real pre-270 save.** The compatibility reasoning
above is derived from reading the persist code, not from reproducing a failure.
The cheapest real check would be to load `0.68.0_epidemic.coverup-marked.sav` and
confirm it loads clean at version 270 — though that save predates the callback
removal and probably has no vaccination in flight, so it would not exercise the
reservation migration.

## Notes for a reviewer

- Lua 5.1 to 5.5 and LuaJIT compatibility: no new syntax, no version-dependent
  functions. `math.abs` and `math.min`/`math.max` are used, all long-standing.
  **Only Lua 5.4 was available locally**, so this is reasoned, not demonstrated.
- The `permanent` keys `vacc_adjacent_square`, `vacc_find_face_direction` and
  `action_interrupt_vaccination` are unchanged, so existing savegame references
  still resolve.
- `Patient.marked_for_vaccination` is **not initialised in the Patient
  constructor**, so it is `nil` on fresh patients. The new methods tolerate that.
- "A patient in a room cannot be vaccinated" is now expressed in **three** places:
  `verifyStaffForVaccination`, `is_in_adjacent_square` and
  `reapproachVaccinationPatient`. They can drift apart, and already have. Worth
  collapsing, but out of scope here.
- `patient.reserved_for` is **not cleared on the success path** — the original
  code did not either, and it is harmless because `marked_for_vaccination` goes
  false. That assumption is what made the missing-callback case a soft-lock rather
  than a harmless no-op.
- `interruptVaccinationActions` cleared `call.assigned` and `nurse.on_call` by hand
  instead of going through `dropFromQueue`, so a call lingered in the queue. With
  the guard from "Two pre-existing call-dispatcher bugs" it was harmless, but any
  future path that strands a call relied entirely on that guard. **Fixed** by *Drop
  the vaccination call through the dispatcher* and *Keep a pickup from being
  cancelled when unassigning a vaccination call*, both on this branch.
- `answerCall`'s pre-emption is untouched by *Keep a call assigned while the staff
  member walks to the room*: a doctor already walking to a room can still be
  preempted by a closer one. That is pre-existing behaviour on `master`, not
  something this branch introduced.
- If a nurse gets stuck during the walk — queueing at a door, say — nothing
  releases the reservation until her walk is interrupted. A periodic check in
  `Epidemic:tick()` would be more robust than relying on the walk finishing.
- This work is Lua only. No C++ was touched, so no build or `ctest` run was
  needed or performed.
