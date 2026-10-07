Fixes a crash from a call-checkpoint action carrying no call.

**Describe what the proposed change does**

- Prevents a crash that ended the day-end staff reshuffle, leaving the game
  unresponsive.
- Corrects an ordering bug that let a checkpoint action be queued with no call
  attached to it.

---

## The crash

```
An error has occurred!
Running: The timer handler.
.../CorsixTH/Lua/calls_dispatcher.lua:556: attempt to index a nil value (field 'call')
stack traceback:
	.../CorsixTH/Lua/calls_dispatcher.lua:556: in field 'on_remove'
	.../CorsixTH/Lua/entities/humanoid.lua:640: in method 'setNextAction'
	.../CorsixTH/Lua/calls_dispatcher.lua:549: in function <...:543>
	.../CorsixTH/Lua/calls_dispatcher.lua:447: in method 'executeCall'
	.../CorsixTH/Lua/calls_dispatcher.lua:369: in method 'answerCall'
	.../CorsixTH/Lua/hospitals/player_hospital.lua:536: in method 'onEndDay'
```

The game then stops responding and the timer handler is disconnected.

It happens while staff are being reassigned between rooms at the end of a day,
during an epidemic cover-up.

## Cause — two defects

### A checkpoint is allowed to carry no call, but nothing handled that

`CallCheckPointAction` explicitly permits it:

```lua
function CallCheckPointAction:CallCheckPointAction(call, on_remove)
  assert(call == nil or
      (type(call) == "table" and type(call.key) == "string"),
      "Invalid value for parameter 'call'")
  self.call = call -- The call the humanoid is on (humanoid.on_call) or nil
```

Nil is a legal value, and the field comment says so. All three consumers
dereferenced it unconditionally anyway: `onCheckpointCompleted`,
`actionInterruptHandler` and `staffActionInterruptHandler`. All three now treat a
nil call as "nothing to complete or unassign". The third would also have crashed
on a checkpoint *starting* rather than being removed, so the guards close both
paths.

### The checkpoint was queued too late

```lua
staff:setNextAction(room:createEnterAction(staff))                    -- ran first
CallsDispatcher.queueCallCheckpointAction(staff, CallsDispatcher.staffActionInterruptHandler)
```

`Humanoid:setNextAction` removes the actions it displaces and runs each
`on_remove` handler. A `CallCheckPointAction` only becomes `must_happen` once it
has **started**, so a checkpoint that is still queued is displaced and its
handler runs.

If the displaced checkpoint carries the **default** handler, then
`CallsDispatcher.actionInterruptHandler` sets `humanoid.on_call = nil`. The second
line above then captures that nil, because `queueCallCheckpointAction` reads
`humanoid.on_call` when it builds the action.

The result is a checkpoint whose `call` is nil but whose `on_remove` is
`staffActionInterruptHandler`. That crashes the game the next time it is displaced
in turn — which is why it appears at a *second* day end rather than the first.

**Fixed by swapping the two lines**, so the call is captured while it is still
set. Queue order is unchanged, because `queueAction` appends while `setNextAction`
replaces a single index.

## The chain

1. A nurse finishes a vaccination call, queuing a checkpoint with the **default**
   handler.
2. At day end, `PlayerHospital:onEndDay` calls `answerCall` on every idle staff
   member, and she is assigned to a room.
3. `setNextAction` displaces that checkpoint, whose handler clears `humanoid.on_call`.
4. The checkpoint queued on the next line captures the nil.
5. A later displacement of that checkpoint runs `staffActionInterruptHandler` on
   nil, and crashes.

## Why the nil guards are kept

With the ordering fixed, a checkpoint built by `sendStaffToRoom` always carries a
call, so the guards are defence in depth. They are worth keeping because
`CallCheckPointAction` permits nil **by design**, so any future caller passing a
humanoid with no `on_call` would hit exactly this crash. It is also worth noting
that `queueCallCheckpointAction` still builds a checkpoint for a humanoid with no
`on_call` at all, which is now harmless but pointless.

## Validation

| Check | Result |
| --- | --- |
| `busted spec/calls_dispatcher_spec.lua` | **12 pass / 0 fail** |
| three nil guards removed | 9 pass / **3 fail** |
| `sendStaffToRoom` ordering reverted | 11 pass / **1 fail** |
| `luacheck --quiet --codes --ranges CorsixTH` | **0 warnings / 0 errors** |
| `python3 scripts/check_whitespace.py` | no findings |
| `git diff --check` | clean |

In game: the crash no longer occurs, and staff are reassigned between rooms at
day end as normal.

Not run: no C++ changed, so no build, no `ctest`, no `clang-format` and no
`clang-tidy`.

## How to reproduce

`REPRODUCTION_nil-call-checkpoint-crash.md`, with
`reproduction/epidemic-coverup-marked.sav` committed alongside. In short: during
an epidemic cover-up, let nurses vaccinate marked patients, then let a day end so
staff are reassigned, and keep playing.

**This is timing-dependent rather than deterministic.** Any interruption between
a nurse vaccinating and her reaching the next action strands a call in the same
way, so picking nurses up and moving them makes it much easier to hit. A save
captured immediately after a nurse has vaccinated someone would be a sharper
reproduction, but none is committed.

## Notes for a reviewer

- No `SAVEGAME_VERSION` change; no persisted state touched.
- The `permanent` keys `vacc_adjacent_square`, `vacc_find_face_direction` and
  `action_interrupt_vaccination` are untouched, so existing savegame references
  still resolve.
- Only `calls_dispatcher.lua` and its tests are modified.
- The five-tile radius in `verifyStaffForVaccination` is untouched here. It is
  being addressed under #3017, which also edits that function, so the two
  changes will need care if they are ever combined.
