# Task context — an already-vaccinated patient is vaccinated a second time

## Status

**Cause found, fixed, covered by a unit test, and reproduced and confirmed in
game.** Committed on `epidemic-vaccination-bug-fixes`.

Not an issue number: found while testing #3017 and reported separately, because
it is unrelated to epidemic parity work. It is a pre-existing defect, present on
`master` at `debb0f4c`.

## The symptom

A patient is vaccinated. The crossed-out icon appears above their head. Pick the
nurse up and put her down again, and shortly afterwards the patient's icon
reverts, a nurse sets off after them, catches them, and **vaccinates them a
second time** — with a second charge.

## Cause

Two things combine, both pre-existing.

**1. A completed call is not always dropped.** A nurse queues a
`CallCheckPointAction` after vaccinating (`CorsixTH/Lua/humanoid_actions/vaccinate.lua`),
and it is that action which drops the call, via
`CallsDispatcher.onCheckpointCompleted`. Interrupt the nurse before she reaches
it — picking her up does exactly that — and it never runs.

`CallsDispatcher:interruptVaccinationActions` (`epidemic.lua`) is the cleanup
path for interrupted vaccination work. It clears `call.assigned` and
`humanoid.on_call`, but it does **not** drop the call, so the call remains in
`self.call_queue[patient]["vaccinate"]`, unassigned.

**2. Nothing checked whether the patient still needed vaccinating.**
`CallsDispatcher:answerCall` (`calls_dispatcher.lua`) scans the entire queue and
consults only `call.verification(staff)`. For a vaccination call that was
`verifyStaffForVaccination`, which checked:

- the staff member is a nurse,
- the nurse is idle,
- neither the nurse nor the patient is inside a room,
- they are within five tiles of each other,

and nothing at all about the patient's state. So any idle nurse who wandered
within range of the stale call answered it, walked over, and vaccinated a patient
who was already vaccinated.

## The fix

`CorsixTH/Lua/calls_dispatcher.lua`, in `verifyStaffForVaccination`:

```lua
  -- The patient may no longer need vaccinating. A call is dropped once the
  -- nurse reports it done, but a nurse interrupted before reaching that point,
  -- such as by being picked up and put down again, leaves the call in the
  -- queue. Without this check the call is answered by whichever nurse next
  -- wanders past, and the patient is vaccinated a second time.
  if not patient.marked_for_vaccination or patient.vaccinated then
    return false
  end
```

Verification is the right place for it: it is the single gate every route to
`CallsDispatcher:executeCall` passes through, so it also covers a stale call left
behind by a patient who was cured, or by an epidemic that ended, rather than only
the pickup case.

`patient.marked_for_vaccination` is `nil` rather than `false` on a patient that
was never marked, which this handles correctly.

## Alternatives considered

**Make `interruptVaccinationActions` drop the call properly**, through
`CallsDispatcher:dropFromQueue`. This addresses the leak rather than the
symptom, but `interruptVaccinationActions` already clears `call.assigned` by
hand, and `dropFromQueue` calls `unassignCall`, whose first line asserts
`assigned.on_call == call` — so ordering would have to be restructured, with
more risk, for a benefit that is redundant once verification is correct.

Left as a known loose end rather than done here.

## Validation

| Check | Result |
| --- | --- |
| `busted spec/calls_dispatcher_spec.lua` | 8 pass / 0 fail |
| same with the guard removed | 6 pass / **2 fail** |
| `luacheck --quiet --codes --ranges CorsixTH` | 0 warnings / 0 errors |
| `python3 scripts/check_whitespace.py` | no findings |
| `git diff --check` | clean |
| C++ changed | none, so no build or `ctest` |

The two tests that fail without the guard are *"refuses a patient who has already
been vaccinated"* and *"refuses a patient who is no longer marked"*.

In game, by the developer: the second vaccination no longer happens, and the
patient keeps the crossed-out icon.

## Reproduction

See `REPRODUCTION_double-vaccination.md`. Needs
`reproduction/epidemic-coverup-marked.sav`, committed alongside.

## Related, not fixed here

**`interruptVaccinationActions` still strands calls in the queue.** Harmless now
— a stranded call fails verification and is dropped when the patient leaves
`infected_patients` — but it is scanned on every nurse meander until then. Worth
tidying so the queue reflects reality.

## Notes for a reviewer

- No `SAVEGAME_VERSION` change; no persisted state touched.
- Nothing outside `verifyStaffForVaccination` and its new tests is modified.
- The five-tile radius in the same function is untouched here. It is being
  addressed separately under #3017, which also edits this function — so the two
  changes will need care if they are ever combined.
- `CallsDispatcher.verifyStaffForVaccination` was previously untested. There was
  no coverage for nurses, vaccination or epidemics anywhere in
  `CorsixTH/Luatest/` or `CorsixTH/CppTest/`.
