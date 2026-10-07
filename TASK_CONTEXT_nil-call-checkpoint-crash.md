# Task context — crash from a call-checkpoint action carrying no call

## Status

**Cause found, fixed, covered by unit tests, and hit and confirmed in game.**
Committed on `epidemic-vaccination-bug-fixes`, second commit.

Pre-existing defect, present on `master` at `debb0f4c`. Found while testing
#3017 and reported separately, because it is unrelated to epidemic parity work.

## The crash

```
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

The game becomes unresponsive and the timer handler is disconnected.

## Cause — two defects

### 1. `CallCheckPointAction` permits a nil call, but nothing handled it

`CorsixTH/Lua/humanoid_actions/call_checkpoint.lua`:

```lua
function CallCheckPointAction:CallCheckPointAction(call, on_remove)
  assert(call == nil or
      (type(call) == "table" and type(call.key) == "string"),
      "Invalid value for parameter 'call'")
  self.call = call -- The call the humanoid is on (humanoid.on_call) or nil
```

Nil is explicitly a legal value, and the field comment says so. But all three
consumers dereferenced it unconditionally:

| Consumer | Crashed on |
| --- | --- |
| `onCheckpointCompleted` | `call.dropped` |
| `actionInterruptHandler` | `action.call.assigned` |
| `staffActionInterruptHandler` | `action.call.assigned` |

All three now treat a nil call as "nothing to complete or unassign". The third
would have crashed on a checkpoint *starting* as well as being removed, so the
guards close both paths.

### 2. `sendStaffToRoom` queued its checkpoint too late

```lua
staff:setNextAction(room:createEnterAction(staff))                    -- ran first
CallsDispatcher.queueCallCheckpointAction(staff, CallsDispatcher.staffActionInterruptHandler)
```

`Humanoid:setNextAction` (`humanoid.lua:615`) skips actions marked `must_happen`,
then removes the rest **downwards** from that index, running each `on_remove`. A
`CallCheckPointAction` only becomes `must_happen` once it has started, so a
checkpoint that is still queued *is* displaced, and its handler runs.

When the displaced checkpoint carries the **default** handler,
`actionInterruptHandler` sets `humanoid.on_call = nil`. The second line above
then captured that nil, because `queueCallCheckpointAction` reads
`humanoid.on_call` at queue time.

Result: a checkpoint with `call = nil` but `on_remove = staffActionInterruptHandler`,
which dereferences it. That checkpoint crashes the game on its **next**
displacement — hence a second day end rather than the first.

**Fixed by swapping the two lines**, so the call is captured while still set.
Queue order is unchanged: `queueAction` appends, `setNextAction` replaces a
single index.

## The full chain

1. A nurse finishes a vaccination call, queuing a checkpoint with the **default**
   handler (`humanoid_actions/vaccinate.lua`).
2. At day end, `PlayerHospital:onEndDay` calls `answerCall` on every idle staff
   member, and she is assigned to a room.
3. `executeCall` -> `sendStaffToRoom` -> `setNextAction` displaces that checkpoint,
   whose handler clears `humanoid.on_call`.
4. The checkpoint queued on the next line captures the nil.
5. A later displacement of that checkpoint runs `staffActionInterruptHandler` on
   nil and crashes.

## Where the earlier reasoning went wrong

The first attempt at this concluded the crash **could not happen**, on the grounds
that `staffActionInterruptHandler` is only used by `sendStaffToRoom`, which is
only reachable via `executeCall`, which sets `humanoid.on_call` before invoking
`execute`.

That holds for the checkpoint being **created**, and not for the checkpoint being
**displaced**, which may be an older one queued by a completely different caller.
The nil came from the displaced action's handler, not from the creation path.

Worth recording: the reasoning was not obviously wrong, it was wrong in one
respect, and reading the traceback's `on_remove` frame as "the action being
created" rather than "the action being removed" is what hid it.

## Validation

| Check | Result |
| --- | --- |
| `busted spec/calls_dispatcher_spec.lua` | 12 pass / 0 fail |
| three nil guards removed | 9 pass / **3 fail** |
| `sendStaffToRoom` ordering reverted | 11 pass / **1 fail** |
| `luacheck --quiet --codes --ranges CorsixTH` | 0 warnings / 0 errors |
| `python3 scripts/check_whitespace.py` | no findings |
| `git diff --check` | clean |
| C++ changed | none, so no build or `ctest` |

The four tests are the three *"without error when there is no call"* cases and
*"keeps the call on the checkpoint when it displaces an earlier checkpoint"*. The
last drives the real `sendStaffToRoom` and `CallCheckPointAction` against a stub
that models `setNextAction`'s skip-and-remove behaviour.

In game, by the developer: the crash is gone.

## Reproduction

See `REPRODUCTION_nil-call-checkpoint-crash.md`, with the same two savegames
committed alongside.

**This one is timing-dependent, not deterministic.** A sharper reproduction
would be a save captured immediately after a nurse has vaccinated someone, since
only the relative order of a vaccination and a room reassignment matters. No such
save is committed. Picking nurses up and moving them around increases the chance
of hitting it, because any interruption between vaccinating and reaching the next
action strands a call in the same way.

## Changes

| File | Change |
| --- | --- |
| `CorsixTH/Lua/calls_dispatcher.lua` | nil guards in three places; two lines swapped in `sendStaffToRoom` |
| `CorsixTH/Luatest/spec/calls_dispatcher_spec.lua` | four tests added |

## Notes for a reviewer

- No `SAVEGAME_VERSION` change; no persisted state touched.
- The `permanent` keys `vacc_adjacent_square`, `vacc_find_face_direction` and
  `action_interrupt_vaccination` are untouched, so existing savegame references to
  them still resolve.
- The nil guards are defence in depth. With the ordering fixed, a checkpoint
  built by `sendStaffToRoom` always carries a call. The guards matter because
  `CallCheckPointAction` permits nil by design, so any future caller that passes
  a humanoid with no `on_call` would hit the same crash.
- `queueCallCheckpointAction` still builds a checkpoint for a humanoid with no
  `on_call` at all, which is now harmless but pointless. Worth revisiting whether
  it should skip instead.
- The five-tile radius in `verifyStaffForVaccination` is untouched here. It is
  being addressed under #3017, which also edits that function.
