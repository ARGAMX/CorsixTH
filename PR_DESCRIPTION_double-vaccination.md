Fixes an epidemic vaccination bug where an already-vaccinated patient could be vaccinated a second time.

**Describe what the proposed change does**

- A nurse will no longer accept a vaccination call for a patient who has already
  been vaccinated, or who is no longer marked for vaccination.
- Stops the player being charged twice for the same vaccination.

---

## The problem

During an epidemic cover-up, a marked patient is vaccinated by a nurse and the
crossed-out icon appears above their head. Pick the nurse up and put her down
again, and shortly afterwards the patient's icon reverts, a nurse sets off after
them, catches them, and **vaccinates them a second time**.

Picking the nurse up is only the most reliable way to trigger it. Any
interruption between a nurse performing the vaccination and reaching her next
action has the same effect.

## The cause

Two pre-existing behaviours combine.

**A completed call is not always dropped.** A nurse queues a
`CallCheckPointAction` after vaccinating, and that action is what drops the call
via `CallsDispatcher.onCheckpointCompleted`. Interrupt the nurse before she
reaches it and it never runs. The cleanup path,
`Epidemic:interruptVaccinationActions`, clears `call.assigned` and
`humanoid.on_call` but does **not** drop the call, so it stays in the dispatcher
queue, unassigned.

**Nothing checked whether the patient still needed vaccinating.**
`CallsDispatcher:answerCall` scans the entire queue and accepts any call the
candidate staff member passes verification for. For a vaccination call that was
`verifyStaffForVaccination`, which checked only that the nurse was an idle nurse,
that neither party was inside a room, and that they were within five tiles —
nothing about the patient at all.

So whichever nurse next wandered within range of the stranded call answered it,
walked over, and vaccinated a patient who was already vaccinated.

## The fix

`verifyStaffForVaccination` now also rejects a patient who is not still waiting
for a vaccination:

```lua
  if not patient.marked_for_vaccination or patient.vaccinated then
    return false
  end
```

Verification is the right place for this. It is the single gate every route to
`CallsDispatcher:executeCall` passes through, so it also covers a call stranded
by a patient who was cured or an epidemic that ended, rather than only the
pick-up case.

### Why not make the cleanup drop the call instead?

`Epidemic:interruptVaccinationActions` could call
`CallsDispatcher:dropFromQueue`, which addresses the leak rather than the
symptom. It already clears `call.assigned` by hand, and `dropFromQueue` calls
`unassignCall`, whose first line asserts `assigned.on_call == call` — so the
ordering would have to be restructured, with more risk, for a benefit that is
redundant once verification is correct. Worth doing separately; not here.

## Validation

| Check | Result |
| --- | --- |
| `busted spec/calls_dispatcher_spec.lua` | **8 pass / 0 fail** |
| same with the guard removed | 6 pass / **2 fail** |
| `luacheck --quiet --codes --ranges CorsixTH` | **0 warnings / 0 errors** |
| `python3 scripts/check_whitespace.py` | no findings |
| `git diff --check` | clean |

The two tests that fail without the guard are *"refuses a patient who has already
been vaccinated"* and *"refuses a patient who is no longer marked"*.

`CorsixTH/Luatest/spec/calls_dispatcher_spec.lua` is new. There was no coverage
for nurses, vaccination or epidemics anywhere in `CorsixTH/Luatest/` or
`CorsixTH/CppTest/` before this.

In game: the second vaccination no longer happens, and the patient keeps the
crossed-out icon.

Not run: no C++ changed, so no build, no `ctest`, no `clang-format` and no
`clang-tidy`.

## How to reproduce

`REPRODUCTION_double-vaccination.md`, with
`reproduction/epidemic-coverup-marked.sav` committed alongside. In short: let a
nurse vaccinate a marked patient, then pick the nurse up and put her down. Before
the fix the patient is vaccinated again; after it, nothing happens.

## Notes for a reviewer

- No `SAVEGAME_VERSION` change; no persisted state is touched.
- Nothing outside `verifyStaffForVaccination` and its new tests is modified.
- The five-tile radius in the same function is untouched here, but is being
  addressed under #3017, which also edits this function. The two changes will
  need care if they are ever combined.
- `Epidemic:interruptVaccinationActions` still strands the call in the queue.
  Harmless, because a stranded call now fails verification and is dropped when
  the patient leaves `infected_patients`, but it is scanned on every nurse
  meander until then.
