# Reproduction — an already-vaccinated patient is vaccinated a second time

## Files

- `reproduction/epidemic-coverup-marked.sav` — a 0.68.0 save, loads in 0.70.1 and
  later. Three epidemic patients in the central area of the hospital, already
  marked for vaccination with the vaccinator tool, and three idle nurses
  nearby.
- `reproduction/epidemic-coverup-unmarked.sav` — the same situation with the
  patients **not** marked, if you would rather mark them yourself with the
  vaccinator tool.

Load the save through the normal **Continue** menu item.

## Steps

1. Load `reproduction/epidemic-coverup-marked.sav` and unpause.
2. Hide the epidemic fax if it is showing, so the three marked patients are
   visible in the central area.
3. Wait for a nurse to reach one of the marked patients. She will walk to them and
   the patient is vaccinated: the crossed-out icon appears above their head and
   the vaccination is charged.
4. **While the nurse is still standing next to the patient, pick her up and put
   her down again.** The cursor is the hand; click and hold on the nurse, drag,
   and release.
5. Now watch the nurse and the surrounding area.

## Before the fix

The patient's icon flickers back to the "marked" icon, the nurse sets off after
the patient again, catches them, and **vaccinates them a second time** — a
second crossed-out icon and a second charge on the books.

Waiting instead of picking the nurse up also works, but takes longer and is less
reliable: any interruption between the nurse performing the vaccination and
reaching her next action leaves the stale call in the queue. Picking the nurse up
makes it immediate.

## After the fix

Step 4 does nothing. The patient keeps their crossed-out icon, the nurse does not
set off after them, and nothing is charged.

## Why picking the nurse up is the trigger

A completed call is dropped by `CallsDispatcher.onCheckpointCompleted`, which is
reached through the `CallCheckPointAction` a nurse queues after vaccinating.
Picking a nurse up cancels her queued actions, so that checkpoint never runs and
the call stays in the dispatcher queue.

`CallsDispatcher:answerCall` then scans the whole queue and accepts any call the
candidate staff member passes verification for. Before this fix
`verifyStaffForVaccination` checked only that the nurse was an idle nurse, that
neither party was inside a room, and that they were within five tiles — it never
checked the patient. So the stale call was answered by whichever nurse next
wandered past, and the patient was vaccinated again.

## Verifying without the in-game route

`CorsixTH/Luatest/spec/calls_dispatcher_spec.lua` covers the fix directly.
Removing the three-line guard makes two of its tests fail:

```
busted spec/calls_dispatcher_spec.lua
```

The relevant cases are *"refuses a patient who has already been vaccinated"* and
*"refuses a patient who is no longer marked"*.
