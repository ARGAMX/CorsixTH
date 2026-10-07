# Task context — #3017, epidemic vaccination of walking patients

## Status

**Problems 1 and 2 implemented, validated by unit tests, and confirmed working in
game by the developer. Committed. Problem 3 is deliberately out of scope.**

The developer decided on 2026-10-05 that problem 3 — idle nurses staying in their
rooms — is **not** to be done inside #3017. It remains open on the issue.

Issue: https://github.com/CorsixTH/CorsixTH/issues/3017

**Two further defects were found on 2026-10-07 by playing the game during review,
and both are committed.** *Keep a call assigned while the staff member walks to the
room* repairs a regression that *Two pre-existing call-dispatcher bugs* on this same
branch introduced; *Send a nurse to a marked patient before an ordinary room* adds a
priority bias for vaccination. Neither is part of the #3017 work itself. Both are
written up in detail below, and the crowd fix is worth reading in full before
touching `sendStaffToRoom` — two earlier attempts at it were wrong and were
disproved in game.

### Branch layout

All of it sits on `ai/3017-epidemic-vaccination`. A second branch,
`ai/3017-drop-stranded-vaccination-call`, points at the same commit.

**Rebased onto `master` on 2026-10-05**, after #3578 merged and upstream took
`SAVEGAME_VERSION` 268 → 269 for patient-cost inflation.

Commits are referred to **by subject, not by hash** — this branch has been rebased
and squashed, and hashes went stale every time. The label in the left column is what
the prose uses; the subject is what `git log --grep` will find.

| Label | Subject | Concern |
| --- | --- | --- |
| `pre-existing-bugs` | Two pre-existing call-dispatcher bugs, neither caused by this issue | **two** defects in one commit: a patient vaccinated twice, and a crash on a nil-call checkpoint. Found while testing #3017, not caused by it |
| `walk-hooks` | Give WalkAction the hooks a vaccination chase needs | walk mechanism: `tileTime`, `setOnTileStep`, `truncatePath` |
| `vaccinate-on-contact` | Vaccinate on contact, and repair saves for the removed callback | plus the 269 → 270 bump and the reservation migration |
| `vaccinate-walking` | Let a nurse vaccinate a patient who is walking | problem 1, and the going-home fix |
| `any-nurse` | Let any nurse answer a vaccination call, at any distance | problem 2 |
| `epidemic-tests` | Cover epidemic.lua's vaccination decisions with tests | `epidemic.lua` coverage |
| `epidemic-docs` | Record the epidemic.lua test coverage in the #3017 documents | the two `.md` files, the commit to strip |
| `renumber` | Renumber the vaccination migrations to 270 after the rebase | moved both migration guards with the bump |
| `crowd-fix` | Keep a call assigned while the staff member walks to the room | **regression from `pre-existing-bugs`**: a crowd of doctors to one room |
| `priority-bias` | Send a nurse to a marked patient before an ordinary room | vaccination losing to the nearest room |
| `fix-docs` | Record the crowd fix and the vaccination priority bias | the two `.md` files, the commit to strip |
| `drop-stranded` | Drop the vaccination call through the dispatcher | the stranded vaccination call, part 1 |
| `pickup-fix` | Keep a pickup from being cancelled when unassigning a vaccination call | part 2: a picked-up nurse could not be repositioned |

`crowd-fix` and `priority-bias` were committed on 2026-10-07, after `epidemic-docs`. Each was
built and tested as its own tree before committing — the crowd fix on its own
first (194/0/0, priority spec reverted), then with the priority bias added
(200/0/0) — and `tools/checksum.sh verify` confirms the tree that was played is
byte-identical to the tree that got committed.

`drop-stranded` and `pickup-fix` **are** merged here, despite what an earlier draft
of this file said. They were cut onto a separate branch, rebased, and then both
branches were fast-forwarded together — so the "not yet merged" note was wrong from
the moment the rebase landed.

Split by logic, helpers before callers, and each commit was verified to lint and
test clean **in its own right** rather than only as a final tree.

### What the rebase forced, and the bug it nearly shipped

The only conflict was `app.lua`: our `267 → 268` bump against upstream's
`268 → 269`. Resolved to **270**, since 269 was taken.

The dangerous part was not the conflict, it was what the bump implied. Both
migrations are guarded by a literal `old < 268`, which after the bump would have
meant **saves at 268 and 269 silently skipped both migrations** — the
`reserved_for` soft-lock returning, and going-home patients keeping their mark.
Bumping the version without moving the guards is the failure mode; the guards are
the thing that has to travel with the number.

Master's own `old < 268` guards in `hospital.lua:511` and `map.lua:967` come from
the upstream 268 bump and must **stay** at 268. Only ours moved.

**And `epidemic_spec.lua` did not catch it.** Every migration case there used a
save from 267, which a guard of `old < 268` also accepts, so the wrong guard
passed the whole spec. `patient_spec.lua` did catch it, because its boundary case
used the immediately-prior version. `epidemic_spec.lua` now has an equivalent
boundary case written as `CURRENT_VERSION - 1`, and it fails for a guard set to
268, 269 or 271. **A migration test that only uses an ancient save does not test
the guard.**

The two documentation files are the final commit on top, which the developer
strips before pushing. `Savegames/` is deliberately **not** committed.

## What the issue asks for

Three separate problems, all labelled `Original Feature`, `P3`, affecting
0.66 through 0.69:

| | Problem | State |
| --- | --- | --- |
| 1 | Nurses cannot vaccinate patients who are walking | **Done** |
| 2 | Nurses only reach patients nearby, not across the hospital | **Done**, but limited by problem 3 |
| 3 | Idle nurses stay in their rooms instead of becoming available | **Out of scope by decision** |

## Observed Theme Hospital behaviour

Recorded from the developer, who has the original game. These are the parity
facts the implementation is built on:

- A patient marked for vaccination **keeps walking normally**. Marking does not
  change the patient's behaviour.
- The patient **never stops when a nurse approaches**.
- When nurse and patient end up in the **same cell**, the nurse pauses briefly
  and the vaccination happens. It has **no effect on the patient's actions**.
- Nurses are **available across the whole hospital**, not just nearby.
- On starting the cover-up, **idle nurses leave their rooms**, provided those
  rooms have no patients or queue.

## The code as found

`CorsixTH/Lua/entities/humanoids/staff/nurse.lua` is 56 lines and contains **no
vaccination logic at all**. CorsixTH already has a call dispatcher that
approximates the original: `callNurseForVaccination`,
`verifyStaffForVaccination`, and `patient.reserved_for` as the exclusivity lock
that stops a second nurse targeting the same patient. So the dispatcher was not
rewritten, per the developer's steer.

The gate that blocked everything was a local function in `epidemic.lua`:

```lua
local function is_static(patient)
  local action = patient:getCurrentAction()
  return action.name == "queue" or action.name == "idle" or action.name == "seek_room" or
      (action.name == "use_object" and action.object.object_type.id == "bench")
end
```

A walking patient's current action is `walk`, so `markedPatientsCallForVaccination`
never created a call for them. No call, no nurse, no attempt.

**There was no test coverage for nurses, vaccination or epidemics at all** —
nothing in `CorsixTH/Luatest/spec/` or `CorsixTH/CppTest/` matched
`vaccin|nurse|epidemic`.

## What was implemented

### 1. Walking patients can be targeted

`Patient:canBeTargetedForVaccination()` in `CorsixTH/Lua/entities/humanoids/patient.lua`
replaces the local `is_static` and accepts a walking patient.

It was deliberately made a **method on Patient** rather than a local, so it is
reachable from a spec. `Epidemic`'s constructor is far too heavy to build under
busted (needs a hospital, world and level_config), whereas a Patient stub is
trivial. The developer approved this refactor for testability.

### 2. The nurse intercepts rather than walking to where the patient was

`Epidemic:_getVaccinationInterceptTile()` in `epidemic.lua`. A nurse and a patient
walk at the same speed unless the nurse is flagged as fast, so standing beside
where the patient is now only works if the nurse happens to be closer than the
route the patient is about to take. The tile is chosen further along the
patient's remaining `WalkAction` route instead.

`vaccinate.lua`'s reachability rule now accepts the **same square** as well as an
adjacent one (`x_diff + y_diff <= 1`), matching the observed same-cell behaviour.
Humanoids do not block each other, so the patient walks into the nurse's tile
rather than being held up by it.

#### The first attempt at this was wrong, and in-game testing caught it

The first version compared **tile counts** and picked the tile minimising
`math.abs(nurse_steps - patient_steps)`, aiming for simultaneous arrival.

It never worked. For a nurse behind a patient on a straight route the two sides
move at the same rate, so the gap is **constant** for every candidate tile:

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

Two things were wrong with it: it compared tiles rather than time, and it aimed
for *simultaneous* arrival when the nurse needs to arrive **first** and wait.

#### Speed is binary, and skill is not a factor

`Staff:updateSpeed` (`staff.lua:365-374`) sets fast/slow/normal from **rank and
fatigue**, not skill: a rested consultant is "fast", and `normal` and `slow" walk
exactly as a patient does. In `walk.lua` only "fast" changes anything, halving the
ticks per tile. So a nurse is either patient-speed or exactly double it, and a
fatigued consultant drops back to patient-speed.

That is why the strategy is expressed in **ticks** rather than branched on speed:

- patient reaches a tile `i` steps ahead after `i * patient_tile_time` ticks
- the nurse reaches it after `nurse_steps * nurse_tile_time` ticks

`WalkAction.tileTime()` is the single source of those figures, and
`action_walk_raw` now uses it too, so the reasoning cannot drift from the walk.

Among the tiles the nurse can reach strictly before the patient, the one with the
**largest head start** is chosen, being least sensitive to the timings being
slightly out. The wait is returned as a third value and carried on the
`VaccinateAction`.

#### What each approach covers

| Approach | Covers |
| --- | --- |
| Per-tile reach check (below) | Nurse closing on a patient from behind, and passing head-on. Works at any speed, since it reacts to actually coming into reach. |
| Intercept ahead and wait | Meeting where routes cross, or where a shortcut gets the nurse there first. |

A patient-speed nurse **cannot** catch a patient walking away along a straight
route — the distance never closes. That is geometry, not a bug. In that case no
tile qualifies, `nil` is returned, and the nurse falls back on walking up to the
patient, which succeeds once their walk ends at a bench or a queue.

#### Per-tile reach check

`WalkAction:setOnTileStep()` in `walk.lua`, called from `action_walk_tick` after
each tile and on arrival. When the patient comes into reach the nurse cuts the
walk short with `WalkAction:truncatePath()`, so the queued vaccination starts
there and then instead of at a square the patient has already left.

`on_next_tile_set` could not be used: `navigateDoor` takes it over.
`WalkAction:truncatePath()` deliberately does not unreserve doors or touch room
state, which is what separates it from an interrupt; `action_walk_interrupt` now
calls it, so that loop exists in one place.

The rule applied mid-walk is `VaccinateAction.isInReach()`, exposed on the class so
that `epidemic.lua` and `vaccinate.lua` share one copy of it rather than two that
could drift apart.

### 3. Vaccinate on contact, then stand still

Observed by the developer in game: the original administers the vaccine **first**
and the nurse only then stands still for a while. The old code queued the 5-tick
idle with `setAfterUse(perform_vaccination)`, so the whole vaccination happened
*after* the pause, and re-checked adjacency — abandoning it if the patient had
drifted. A patient on the move always drifts, so it always failed.

The vaccination now commits immediately on contact, and the idle follows as a
pure stand-still beat with no re-check. Queue order is preserved
(`idle`, `checkpoint`, `answer`) so the dispatcher call still completes the same
way.

`perform_vaccination` and its `action_perform_vaccination` persistable marker
were removed as they became unused. **Nothing references either.** Narrow
compatibility consequence: a save with an in-flight vaccination that resumes
under this code would no longer find that closure. Not version-guarded.

### 4. Re-approach instead of giving up

Observed by the developer in game: nurse and patient walking towards each other
pass each other, the nurse arrives at the square the patient already left, and
catches them only much later. `Epidemic:reapproachVaccinationPatient()` aims
again from where the nurse now stands rather than abandoning and waiting to be
re-dispatched.

**This is a mitigation, not a deterministic fix.** The adjacency check still
happens on *arrival*, so a crossing is caught far more often but not always. A
deterministic fix needs a per-tile check inside `WalkAction`, which means a new
`on_tile_step` hook (the existing `on_next_tile_set` is owned by `navigateDoor`
and would be clobbered), a patient reference persisted onto the walk action, and
sharing the adjacency predicate between two files. Deliberately not done without
agreement.

**This was a bug I introduced**, reported by the developer: a patient walking
*through a door* still reads as `walk`, so the re-approach kept re-engaging, the
give-up path was never reached, and the reservation was held forever. Fixed by
bailing in `reapproachVaccinationPatient` when `patient:getRoom()` is set. The
guard is on the **patient's** room only — a nurse passing *through* a room while
pathing would transiently be "in" one, and bailing there would drop a chase she
could still win.

### 5. Any nurse may answer, at any distance

`verifyStaffForVaccination` had a 5-tile **Chebyshev** limit, tested per axis
(`x_diff <= 5 and y_diff <= 5`), so an 11x11 square rather than a circle.

Removed entirely. The radius was never choosing between nurses —
`getPriorityForVaccination` already scores by path distance with a `+10000`
penalty for unreachable, so a distant nurse was never the one that would have
been chosen unless no nearer nurse existed. The radius only suppressed the call
in exactly the case it existed to suppress.

Also added a guard that the patient **still needs vaccinating**. See below.

### 6. Two pre-existing bugs found while testing

Neither is caused by this work. Both were confirmed by the developer in game.

**An already-vaccinated patient could be vaccinated again.** Picking a nurse up
interrupts her queued `CallCheckPointAction` before it runs, so
`onCheckpointCompleted` never drops the call; `interruptVaccinationActions` only
nils `call.assigned` and `nurse.on_call`, leaving the call in `call_queue`. And
`verifyStaffForVaccination` never checked the patient's state, so whichever nurse
next wandered within range answered the stale call. Fixed by the
still-needs-vaccinating guard in `verifyStaffForVaccination`.

**A crash from a nil-call checkpoint.** `CallCheckPointAction`'s own constructor
explicitly permits a nil call (`call_checkpoint.lua:27`, and the field comment
says "or nil"), but all three consumers dereferenced it unconditionally:
`onCheckpointCompleted`, `actionInterruptHandler`, `staffActionInterruptHandler`.
All three now guard. The third would also have crashed on a checkpoint *starting*,
not only being removed.

### The origin of the nil call — found, and it is a second pre-existing bug

`sendStaffToRoom` did its two operations in the wrong order:

```lua
staff:setNextAction(room:createEnterAction(staff))                    -- :553
CallsDispatcher.queueCallCheckpointAction(staff, staffActionInterruptHandler)  -- :554
```

`Humanoid:setNextAction` (`humanoid.lua:615`) skips actions marked
`must_happen`, then removes the rest from that index **downwards**, running each
`on_remove`. A `CallCheckPointAction` only becomes `must_happen` once it has
started, so a *pending* checkpoint is displaced and its handler runs.

If the displaced checkpoint carries the **default** handler,
`actionInterruptHandler` sets `humanoid.on_call = nil`
(`calls_dispatcher.lua:424`). Line 554 then captures that nil, because
`queueCallCheckpointAction` reads `humanoid.on_call` at queue time. The result is
a checkpoint whose `call` is nil but whose `on_remove` is
`staffActionInterruptHandler`, which dereferences it. That checkpoint then
crashes the game the next time it is displaced in turn.

The chain was therefore: a nurse finishes a vaccination call, queuing a
checkpoint with the default handler; later she answers a room-staffing call at
day end; `setNextAction` displaces that checkpoint and clears `on_call`; the new
checkpoint is queued with no call; a subsequent displacement crashes.

**Fixed by swapping the two lines**, so the call is captured while it is still
set. `queueAction` appends and `setNextAction` replaces index `i`, so the
resulting queue order is unchanged.

> **This swap was itself a regression, repaired by *Keep a call assigned while the staff member walks to the room*.** The reorder was
> never necessary — only the capture was — and it broke the queue. See section 9.

The earlier reasoning that this could not happen was wrong in one respect: it
assumed every checkpoint holding `staffActionInterruptHandler` came from a path
that had just set `on_call` via `executeCall`. That holds for the checkpoint
being *created*, but not for the checkpoint being *displaced*, which may be an
older one.

### 7. A nurse chased a cured patient out of the hospital — a regression I introduced

Found by the developer in game: a patient was treated, walked out of the hospital,
and a nurse followed them off the premises.

**This is a regression from problem 1, not a pre-existing bug.** The old
`is_static` returned false for a `walk` action, so a patient on their way out was
never a call target at all. Making walking patients targetable is the whole point
of problem 1, and it necessarily makes a *walking, cured* patient targetable too.
The `is_static` check was doing two jobs: rejecting patients who were moving, and
— by accident — rejecting patients who were leaving.

Two things combined:

1. `Epidemic:checkPatientsForRemoval` only drops a `going_home` patient when a
   cover-up is **not** running:

   ```lua
   if (not self.coverup_selected and (infected_patient.going_home or infected_patient.going_to_die)) or
       infected_patient.dead or infected_patient.tile_x == nil then
     table.remove(self.infected_patients, i)
   end
   ```

   That guard is **deliberate** and was left alone. It keeps patients who leave
   during a cover-up counting towards the epidemic outcome, so the player cannot
   trivially win by letting patients walk out. It is a scoring decision.

2. `Patient:goHome` dropped the vaccination call **once**, at that moment:

   ```lua
   if not self.vaccinated then
     self.world.dispatcher:dropFromQueue(self)
   end
   ```

   But `marked_for_vaccination` was left set. `markedPatientsCallForVaccination`
   runs on every epidemic tick and re-creates the call, so the nurse chase
   restarted from scratch and repeated.

The layering point: the epidemic's patient list is a **scoring** concern and
should stay as it is; vaccination targeting is a **gameplay** concern and belongs
in the patient layer. So the fix is here rather than in `checkPatientsForRemoval`.

`Patient:clearVaccinationMark()` clears `marked_for_vaccination`,
`vaccination_candidate` and the epidemic icons. `goHome` calls it after the
existing `dropFromQueue`, for every reason a patient leaves — cured, evacuated,
or walking out over prices.

Clearing the mark is sufficient on its own, because `verifyStaffForVaccination`
already rejects a patient who is no longer marked. That covers a call that was
**already** queued at the moment the patient started leaving.

`Patient:canBeTargetedForVaccination` additionally refuses outright when
`going_home`, `going_to_die` or `dead`. That is belt-and-braces: the mark is
cleared on the way out, but a player can still click a leaving patient with the
vaccinator tool, since `isValidEpidemicTarget` only checks `infected and not
marked_for_vaccination`.

**Not version-guarded and savegame-visible.** A save with a patient mid-`goHome`
on resume will have the mark cleared, which is the intended behaviour. No
`SAVEGAME_VERSION` bump.

### 8. *Keep a call assigned while the staff member walks to the room*

Found by the developer in game on 2026-10-07: a room needing one doctor got a
**crowd** of free doctors converging on it, and with several rooms holding
patients they all converged on **one** room. Verified absent on `master`.

**This is a regression from `pre-existing-bugs` on this same branch.** Not pre-existing,
and not caused by the vaccination work.

#### The mechanism

`sendStaffToRoom`'s else branch, after `pre-existing-bugs`:

```lua
CallsDispatcher.queueCallCheckpointAction(staff, staffActionInterruptHandler)  -- appends
staff:setNextAction(room:createEnterAction(staff))                             -- displaces it
```

Two facts collide. `Humanoid:queueAction` **appends** to the end of the queue
(`humanoid.lua:686`). `Humanoid:setNextAction` (`humanoid.lua:615`) skips
`must_happen` entries, then removes everything from that index **downwards**,
running each `on_remove`. And a `CallCheckPointAction` only sets
`must_happen = true` when it *starts* (`call_checkpoint.lua:38`).

So the checkpoint queued on the first line is never protected, and the
`setNextAction` on the second line removes it and runs
`staffActionInterruptHandler`, which clears `call.assigned` and `humanoid.on_call`.

The call is **unassigned, not dropped** — so it stays in `call_queue`. Then
`CallsDispatcher:answerCall` finds it assignable and hands it to **any idle
doctor**, each of whom walks to the same room. That is the crowd. A doctor already
walking there has had `on_call` cleared, so `Staff:isIdle` also reports *him* free.

`Room:getMissingStaff` (`room.lua:247`) compounds the appearance of it by only
counting staff in `self.humanoids`, so it cannot see the doctor on his way. That
is a symptom, not the cause.

#### The fix

Keep `master`'s queue order **and** `pre-existing-bugs`'s capture, and do both in one
sequence rather than trading one for the other:

```lua
local call = staff.on_call
staff:setNextAction(room:createEnterAction(staff))
CallsDispatcher.queueCallCheckpointAction(staff,
    CallsDispatcher.staffActionInterruptHandler, call)
```

`queueCallCheckpointAction` gained an optional third `call` parameter. When nil it
reads `humanoid.on_call` as before, so **no other caller changes** and the
default-handler path is untouched.

#### What I got wrong, twice — read this before touching that handler

The `callForStaff` inside `staffActionInterruptHandler` **looks** like the cause
and it is not. It reaches `enqueue`, which returns early because the key `Doctor1`
is already in `call_queue`, so it never creates a second call and never reaches
`findSuitableStaff`. It is a no-op.

I spent two fixes on it before the developer tested them and found neither
changed anything:

1. Reversing the two statements in `sendStaffToRoom` back to `master`'s order.
   That would have reintroduced the nil-call crash `pre-existing-bugs` exists to fix.
   Caught by the existing test at `calls_dispatcher_spec.lua:83`.
2. Removing the `callForStaff` from `staffActionInterruptHandler`. A legitimate
   reading — `onCheckpointCompleted` clears `call.assigned` when a checkpoint
   *starts*, so a still-assigned call belongs to a checkpoint that never ran, and
   an interruption while working never reaches that handler at all. So the
   re-request looked redundant. It was redundant, but removing it addressed
   nothing, because the damage was the unassignment on the two lines above it.
   Confirmed in game not to help.

**The clue that settled it was the developer's own second observation** — *"even
with several calls they all go to just one room"*. A call that stays
queued-but-unassigned is a structural explanation for exactly that, and it was in
my own first report. I theorised past it instead of reading it. A symptom that
seems structurally impossible is a fact about the queue, not noise to explain
away.

**Also worth recording:** going back to `master` and running the new spec there
answered in one tool call what two speculative fixes had not — 5/5 pass on
`master`, 5/5 fail on the branch. After two wrong diagnoses, diffing against a
known-good branch is the move, not a third guess.

#### Tests

`CorsixTH/Luatest/spec/room_staff_call_spec.lua`, 5 cases, new file. Requires in
order: entity, humanoid, humanoid_action, walk, call_checkpoint, staff, nurse,
room, calls_dispatcher. The fixture **models** `Humanoid:setNextAction` by hand —
skip `must_happen`, displace the rest downwards running `on_remove` — because the
real method needs `TheApp.humanoid_actions`, which busted does not load.

| Baseline | Result |
| --- | --- |
| revert to `pre-existing-bugs`'s order | **0 pass / 5 fail** |
| keep the order, drop the pre-read | **1 fail** — the nil-call case |
| `master`'s `calls_dispatcher.lua` | 4 pass / 1 fail — the one failure is the nil-call case, which `master` lacks |
| both halves in place | **5 pass / 0 fail** |

The `master` result is the useful one: it shows the crowd tests are satisfied by
`master`'s ordering and the single failure is exactly `pre-existing-bugs`'s contribution.

#### What the spec does *not* establish

The stub models `setNextAction` rather than calling it, so the suite is a guard
against reordering those lines, not evidence that the crowd is gone. **The
developer's in-game observation is the real evidence.** This is the same failure
mode that shipped broken on #3566, where a recording stub passed while the
behaviour was wrong.

The multi-room case — several rooms with queued patients all converging on one —
cannot be tested in game, because a patient occupies one room. It is covered by
the spec only. I asked the developer to perform that test without checking it was
possible, which wasted a round and left the most distinctive symptom untested.

### 9. *Send a nurse to a marked patient before an ordinary room*

Also found in game, same session. `getPriorityForVaccination` and
`getPriorityForRoom` are both scored on path distance, so with no bias the nearest
room always won and a marked patient was only vaccinated when no room happened to
be closer. In the original game a nurse with marked patients waiting goes to them
and leaves the rooms.

The bias is `-10000`, bounded deliberately:

| Score | Source | Outranks a marked patient? |
| --- | --- | --- |
| at worst `-40` | `-(5 * queue length) - (40 * fatigue) - 50`; bounded because fatigue is a 0..1 fraction, so `-40 * fatigue` maxes at `-40` | yes |
| `-200000` | `door.queue:hasEmergencyPatient()` | **no** |
| `-100000` | room needs Researcher, Psychiatrist or Surgeon | **no** |

I initially wrote in the source comment that the fatigue term was unbounded. It is
not — that correction is in the committed comment.

Additive: only a starting score changes, no existing path modified. Six tests in
`calls_dispatcher_spec.lua`, including that an emergency and a specialist-only room
still win.

Problem 3 — idle nurses staying in their rooms — remains out of scope by the
developer's decision of 2026-10-05. Its code map is under "Known gaps" below.

## Savegame compatibility

**`SAVEGAME_VERSION` 269 → 270**, comment
`-- vaccinate walking patients; drop the mark on patients leaving`.

`App:checkCompatibility` accepts a save when `app_version >= save_version`, so
bumping forward rejects nothing. No `release_table` entry is needed either:
`getReleaseData` clones the last release and substitutes the version for anything
that is not a release version, and 267 was already not one (the table stops at
0.70.1 = 254).

### Persisted things that changed, and what each needed

| Change | Persisted? | Migration needed |
| --- | --- | --- |
| `Patient:goHome` clears the mark | new behaviour only, but a patient already part-way out does not go through `goHome` again | **yes** — `Patient:afterLoad` |
| removed permanent `action_perform_vaccination` | **yes**, an `IdleAction.after_use` reference | **yes** — `Epidemic:afterLoad` |
| `VaccinateAction.wait_ticks` | new field | no — read as `if wait_ticks and wait_ticks > 0` |
| `WalkAction.on_tile_step` | new field | no — nil-guarded at both call sites |
| `permanent"vacc_adjacent_square"` split from its definition | key unchanged | no — existing references still resolve |
| `VaccinateAction.isInReach`, `WalkAction:truncatePath` | methods, not fields | no |

`action_perform_vaccination` was the **only** persistable removed, and
`vacc_adjacent_square` is the only key touched. Both verified against
`git diff HEAD`.

### A missing permanent resolves to nil, silently

`persist_lua.cpp` reads a persisted reference as `permanents[name]` — a plain
`lua_gettable`. A name that is no longer registered yields **nil with no error**,
and `idle.lua:62` guards `if action.after_use then`. So an old save does not
crash; it loses the vaccination quietly.

The consequence is worse than a lost vaccination, though. The old code stood the
nurse still and ran the vaccine *after* the pause, so a save taken during that
pause leaves:

- the patient still `marked_for_vaccination`,
- the nurse still holding `patient.reserved_for`,
- no `vaccinate` action left in her queue.

`markedPatientsCallForVaccination` skips any patient with `reserved_for` set, and
`dropFromQueue` does **not** clear `reserved_for` (only `unassignCall` runs, and
it touches `call.assigned` and `humanoid.on_call`). So the patient can never be
vaccinated again for the rest of the game, and a nurse stays reserved for them.
Note the success path never cleared `reserved_for` either — it relied on
`marked_for_vaccination` going false, which here it does not.

### The two migrations

Both are version-guarded and follow the shape of the existing version 66
migration in `World:afterLoad`, which repairs the same broken invariant for
objects in a staff room and `gameLog`s what it released.

**`Patient:afterLoad`, `old < 270`** — takes the vaccination mark off a patient
who is `going_home`, since `goHome` will not run again for them.

**`Epidemic:afterLoad`, `old < 270`** — walks `infected_patients` and releases any
reservation held by a nurse with no pending `VaccinateAction` for that patient.
`gameLog`s each release. Only the patient and the reserving nurse are touched, so
a nurse merely passing through a room while pathing is left alone — the same
reasoning as the version 66 migration.

`Hospital:afterLoad` calls `Epidemic:afterLoad` (`hospital.lua:512`) before
`World:afterLoad` reaches the patients, so the two run in that order. They are
independent and neither depends on the other.

**This second migration is the most speculative part of the whole change** and
wants close review. It is a heuristic: it infers "the vaccination was lost" from
the absence of a pending action, rather than from anything the save records. It
is deliberately conservative — it only ever *clears* a reservation, never creates
one, so a false positive costs a redundant re-dispatch rather than a stuck
patient.

## Known gaps and open questions

### epidemic.lua coverage — closed 2026-10-05

**This gap is now closed. `CorsixTH/Luatest/spec/epidemic_spec.lua`, 25 tests.**

I had asserted for several sessions that `epidemic.lua` "cannot be loaded under
busted because it pulls in the whole world", and put that in two committed
documents as the reason the gap was acceptable. **It was wrong.** A bare
`require("epidemic")` succeeds. The only load-time dependency is
`corsixth.require("announcer")`, and `Luatest/corsixth.lua:25` aliases
`corsixth.require` to plain `require`.

**The require chain is order-sensitive and that is the real trap.** Each file
subclasses the one before it, so `class.lua` raises `Superclass not defined at
subclass definition` if the order is wrong. What works:

```lua
require("class_test_base")
require("corsixth")
require("entity")
require("entities.humanoid")
require("humanoid_action")
require("humanoid_actions.walk")
require("humanoid_actions.vaccinate")
require("entities.humanoids.patient")   -- VaccinateAction asserts class.is(_, Patient)
require("entities.humanoids.staff")
require("entities.humanoids.staff.nurse")
require("epidemic")
```

I lost time twice to this: once loading `nurse` without `Staff` before it, and
once writing a probe harness whose regex wanted "successes" and got "1 success",
which made a passing module look like a failure. Both looked like evidence about
`epidemic.lua` and neither was.

**`watchForVaccinationPatient` is module-local** and cannot be required. It is
tested through the walk that `reapproachVaccinationPatient` queues, reading
`walk.on_tile_step` off it and calling that. That is the honest way to reach it,
and it doubles as proof the callback is actually wired up.

The migration coverage drove out one real arithmetic error of mine: I asserted the
intercept tile for a four-tile route was (3,1) when the largest head start is at
(4,1). The test caught it.

`calls_dispatcher.lua`, `walk.lua` and `vaccinate.lua` **do** load, so they are
covered. Two things were needed to get at them:

- `is_in_adjacent_square` was defined as `local x = permanent"key"(function ...)`,
  and the harness replaces `permanent` with a stub returning a placeholder table,
  so the rule was uncallable. Splitting the definition from the registration —
  `permanent"vacc_adjacent_square"(is_in_adjacent_square)` — is behaviourally
  identical in the real runtime, since `permanent` with one argument registers
  and returns it, and makes the rule testable.
- The reachability rule returns **nothing** rather than `false` when the squares
  are too far apart. In the last argument position Lua truncates such a call to
  zero values, so `assert.is_falsy(rule(a, b))` fails with "got: 0 arguments".
  The spec routes the result through a local.

### The room rule is duplicated in three places

`verifyStaffForVaccination`, `is_in_adjacent_square` and now
`reapproachVaccinationPatient` each independently encode "a patient in a room
cannot be vaccinated". They can drift apart, and already have. Worth collapsing.

### `interruptVaccinationActions` still strands calls — **fixed 2026-10-07**

It cleared `call.assigned` and `nurse.on_call` by hand instead of going through
`dropFromQueue`, so the call lingered in the queue. With the still-needs-
vaccinating guard it was harmless — it fails verification and is dropped when the
patient leaves `infected_patients` — but any future path that strands a call
relied entirely on that guard, and `unassignCall` asserts
`assigned.on_call == call`.

Fixed by `drop-stranded` and `pickup-fix`, which route through `dropFromQueue`.
**Both are on this branch.** They were cut onto `ai/3017-drop-stranded-vaccination-call`,
rebased onto this branch, and then the two branches were fast-forwarded together —
so an earlier draft of this file calling them "not yet merged" was wrong from the
moment the rebase landed, and stayed wrong through several edits. The developer's
in-game test confirmed a nurse picked up and put down is picked up correctly, twice.

### A nurse stalled mid-approach for an unrelated reason

If a nurse gets stuck during the walk (queueing at a door, say), nothing
releases the reservation until her walk is interrupted. A periodic check in
`Epidemic:tick()` would be more robust than relying on the walk finishing.

### Problem 3, and why my framing of it was wrong

Out of scope by the developer's decision on 2026-10-05. The notes below exist
because the framing in this file was wrong until a later code map checked it.

I had recorded the blocker as `verifyStaffForVaccination` rejecting a nurse who
is `getRoom()`, with `answerCall` reachable only from `MeanderAction`. Both halves
are true and neither is the operative cause:

1. **`meander.lua:33` guards the entire answer-call branch on `and not room`.** A
   nurse in a ward never reaches `answerCall` at all. She is not disqualified,
   she simply never looks.
2. **`callNurseForVaccination` never offers the call proactively.** It parks the
   call straight into `call_queue` (`calls_dispatcher.lua:171-176`) and never
   calls `findSuitableStaff`, unlike `callForStaffEachRoom` which routes through
   `enqueue` (`:77` → `:288`).

So removing the `getRoom()` clause from the verifier would have changed nothing on
its own. Verified by reading, not by experiment.

Useful contrast for whoever does pick it up: `verifyStaffForRoom`
(`calls_dispatcher.lua:496-509`) **does** let a staff member be pre-empted out of
a different room, gated on the `staff_allowed_to_move` policy (default `true`),
and `getPriorityForRoom` only applies a −50 demerit for being in a room. The
vaccination verifier is the odd one out: an unconditional block, no policy
consultation, no priority demerit. A ward nurse is otherwise a perfectly good
candidate for a room-staffing call, and `sendStaffToRoom:558` walks her straight
out of the ward.

Also worth knowing: `Epidemic:startCoverUp` (`epidemic.lua:396-408`) touches no
nurse at all — it opens the timer, prunes the infected list and sets the mood
icon. There is no existing epidemic-side hook for staff availability.

`Staff:isIdle` is already `true` for a nurse in an empty ward; the "no patients
or queue" precondition in the issue text already exists in code as
`Room:isRoomInDemand()` (`room.lua:758-766`).

Related latent bug, **not** fixed and not part of this work: `room.lua:606` reads
`self.active` but `Room` only ever sets `self.is_active`, so that branch is dead.

### Splitting the change

Not decided. The diff spans three separable concerns: problem 1 (walking
patients), problem 2 (the radius), and the two pre-existing bugs. The developer
earlier agreed these "could generally be treated as separate tasks", and this
change mixes them. Options:

1. One PR covering all of it, with the pre-existing bugs called out.
2. Problem 1 + problem 2 together (both "Original Feature" parity work), and
   the two bugs split out as their own fix.
3. Four separate PRs.

Recommendation: option 2. The parity work belongs with the issue; the crash and
the double vaccination are unrelated defects that would be easier reviewed and
backported alone.

## Validation performed

| Check | Result |
| --- | --- |
| `busted spec/epidemic_spec.lua` | **26 pass / 0 fail** (new, added 2026-10-05) |
| `busted spec/entities/humanoids/patient_spec.lua` | 20 pass / 0 fail (new) |
| `busted spec/humanoid_actions/walk_spec.lua` | 6 pass / 0 fail (new) |
| `busted spec/humanoid_actions/vaccinate_spec.lua` | 8 pass / 0 fail (new) |
| `busted spec/calls_dispatcher_spec.lua` | **18 pass / 0 fail** (6 added 2026-10-07) |
| `busted spec/room_staff_call_spec.lua` | **5 pass / 0 fail** (new, 2026-10-07) |
| `busted`, full suite | **200 pass / 0 fail** |
| same on clean `master` | 117 pass / 0 fail |
| `luacheck --quiet --codes CorsixTH/Lua CorsixTH/Luatest` | 0 warnings / 0 errors, 323 files (master: 317) |
| `tools/preflight.sh` | **5 passed, 0 failed** |
| `tools/checksum.sh verify` | **3 OK, 0 changed/missing** |
| `git diff --check` | clean |
| C++ files changed | 0, so no build or `ctest` needed |

All figures re-measured on 2026-10-07 against the tree at `priority-bias`, not carried
over from the earlier draft.

The suite is green because upstream PR #3578 (merged 2026-10-06) pinned the RNG in
`vip_spec`. Before that it failed intermittently against an unseeded
`math.random`; it was not caused by this branch, failed on clean `master` too, and
no vip file appears in the diff.

**Both new commits were verified as their own trees before committing**, not only
as a final tree: the crowd fix alone (priority spec reverted) was 194/0/0 with
preflight 5/5, and adding the priority bias gave 200/0/0. `checksum.sh` was
written before the split and verified after, so the tree the developer played is
byte-identical to the tree committed.

**Regression value was demonstrated for each guard** by removing it and
confirming the failure, then restoring:

| Removed | Result |
| --- | --- |
| walk support in `canBeTargetedForVaccination` | 2 failures |
| the 5-tile radius | 1 failure |
| the three nil-call guards | 3 failures |
| the `sendStaffToRoom` ordering | 1 failure |
| `WalkAction.tileTime` ignoring speed | 1 failure |
| `WalkAction:truncatePath` truncating wrongly | 1 failure |
| same-cell reverted to strictly adjacent | 3 failures |
| the `wait_ticks` field | 1 failure |
| `clearVaccinationMark` keeping the mark | 4 failures |
| the `going_home`/`going_to_die`/`dead` guard in `canBeTargetedForVaccination` | 3 failures |
| `goHome` no longer clearing the mark | 1 failure |
| the whole `old < 270` patient migration | 1 failure |
| that migration off by one (`old < 267`) | 1 failure |
| its `going_home` guard | 1 failure |
| `epidemic.lua`: drop the `old < 270` migration | 1 failure |
| `epidemic.lua`: drop the room guard in `reapproach` | 1 failure |
| `epidemic.lua`: allow arriving at the same tick | 1 failure |
| `epidemic.lua`: take the first qualifying tile | 3 failures |
| `epidemic.lua`: remove the lookahead cap | 1 failure |
| `epidemic.lua`: unwire the tile-step callback | 2 failures, 4 errors |
| `epidemic.lua`: drop the reach check in the callback | 2 failures |

The first of those last three is the reported chase itself: `patient_spec.lua`
calls the real `Patient:goHome("cured")` with the hospital, dispatcher and
despawn path stubbed around it, and asserts the mark is gone and the call was
dropped.

**Not covered by any test: the `Epidemic:afterLoad` migration.** See the known
gap below.

## In-game testing by the developer

Confirmed working, in stages:

1. Walking patient now gets vaccinated.
2. Nurses now cross the hospital for a marked patient.
3. Fixed: nurse entering a room mid-chase releases the call and the patient, and
   the icon updates.
4. Fixed: picking a nurse up after a vaccination no longer causes a second
   vaccination.
5. Fixed: the nil-checkpoint crash.
6. Fixed: a nurse no longer follows a cured patient out of the hospital.
7. Fixed on 2026-10-07 (`crowd-fix`): a room needing one doctor gets **one**
   doctor, not a crowd of free doctors.
8. Confirmed working on 2026-10-07 (`priority-bias`): a nurse with a marked patient
   goes to the patient rather than the room.

**`crowd-fix` and `priority-bias` were both found this way — by the developer playing
the game — and neither was caught by a test.** Items 7 and 8 are the second and
third time on this branch that play found something the suite could not.

**Not re-tested since the radius removal, the crash fix, or the going-home fix.**
The crowd fix and the priority bias were both confirmed in game.

**Not tested at all, and not testable in game:** the multi-room case behind the
crowd — several rooms with queued patients all converging on one room. A patient
occupies one room, so the state cannot be arranged by playing. I asked for that
test without checking it was possible, which cost a round and left the most
distinctive symptom of the regression uncovered by observation. The spec covers it.

Still to check in game for the going-home fix: that the epidemic icon
(`epidemy2` marked, `epidemy3` nurse assigned) actually disappears from a leaving
patient, not just that the chase stopped. `clearVaccinationMark` calls
`removeAnyEpidemicStatus`, which is unit-tested only by being observed to be
called, not by checking the mood ladder.

## Test savegames

`Savegames/` in the repository root, untracked:

- `0.68.0_epidemic.coverup-marked.sav` — three epidemic patients in the central
  area, already marked for vaccination, with three idle nurses nearby. This is
  the one to test with.
- `0.68.0_epidemic.coverup-unmarked.sav` — same, unmarked; mark them yourself
  with the vaccinator tool.

Both are 0.68.0 saves and load in 0.71.0. `Savegames/` should not be committed.

## Reproducing and re-testing

- Reproduce with `midi_api` irrelevant; no MIDI device needed.
- Any XMI or non-XMI music aside, this needs an epidemic with patients marked
  for vaccination and at least two enabled tracks.
- To check the nurse-crosses-the-hospital behaviour, put the marked patients far
  from the nurses.
- To check problem 3 remains open, watch nurses parked in wards: they will not
  respond.
- To check `crowd-fix`, no epidemic is needed: any room with a patient queued and
  several free doctors will do. **Use the `macos-arm64-dev` build.** The
  `macos-arm64-rel` build has `USE_SOURCE_DATADIRS=OFF` and reads Lua from the
  installed copy outside the checkout, so it cannot see a source edit at all.
- To check `priority-bias`, start an epidemic, mark a patient, and watch which the
  nurse commits to when a room is also in reach.

## Lessons from the 2026-10-07 session

Recorded because the failure pattern is the point, not the fix.

- **Read the developer's symptom literally.** *"Even with several calls they all
  go to just one room"* was the whole diagnosis — a call left queued-but-
  unassigned — and it was in my own first report. I theorised past it twice. A
  symptom that seems structurally impossible is a fact about the data structure,
  not noise to explain away.
- **The obvious culprit can be innocent.** `staffActionInterruptHandler`'s
  `callForStaff` looks like the bug and is a no-op, because `enqueue` returns
  early on an already-queued key. Two fixes went into it before that was checked.
  When a line "cannot plausibly have the effect you are attributing to it", verify
  that before editing it.
- **After two wrong diagnoses, diff against a known-good branch.** Checking out
  `master` and running the new spec there answered in one call what two
  speculative fixes had not: 5/5 on master, 5/5 on the branch. A third guess would
  have been a fourth guess.
- **Ask whether a test instruction is performable before giving it.** I asked for
  patients in three rooms at once; a patient occupies one room. The step was
  impossible, so the most distinctive symptom went unobserved.
- **A hand-off that says "no rebuild needed" must name the binary.** Saying that
  without naming the build sent the developer to `macos-arm64-rel`, which cannot
  see the change, and a working fix looked like it had failed. Their conclusion was
  reasonable; my instruction was incomplete.
- **Check the branch actually contains the change you are describing.** I told the
  developer a fix was ready on a branch it was not on — it was in a stash on a
  different branch — and the symptom they saw was the old behaviour.

## Notes for a reviewer

- Lua 5.1 to 5.5 and LuaJIT compatibility: no new syntax, no version-dependent
  functions. `math.abs` and `math.min`/`math.max` are used, all long-standing.
- **`SAVEGAME_VERSION` bumped 269 → 270**, with the two migrations above. See
  "Savegame compatibility" for what each persisted change needed.
- `Patient.marked_for_vaccination` is **not initialised in the Patient
  constructor**, so it is `nil` on fresh patients. The new method tolerates that.
- The `permanent` keys `vacc_adjacent_square`, `vacc_find_face_direction` and
  `action_interrupt_vaccination` are unchanged, so existing savegame references
  to them still resolve.
- `patient.reserved_for` holds a direct nurse reference and is the de-facto
  lock preventing double dispatch. It is cleared on the give-up path and in
  `interruptVaccinationActions`, but **not on the success path** — harmless
  because `marked_for_vaccination` goes false, and pre-existing.
