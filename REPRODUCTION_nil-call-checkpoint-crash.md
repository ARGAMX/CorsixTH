# Reproduction — crash from a call-checkpoint action carrying no call

## Files

- `reproduction/epidemic-coverup-marked.sav` — a 0.68.0 save, loads in 0.70.1 and
  later. Three epidemic patients in the central area, already marked for
  vaccination, and three idle nurses nearby.
- `reproduction/epidemic-coverup-unmarked.sav` — the same, unmarked, if you would
  rather mark them yourself with the vaccinator tool.

Load through the normal **Continue** menu item.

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
	.../CorsixTH/Lua/world.lua:938: in method 'onTick'
```

The game then becomes unresponsive and the timer handler is disconnected.

## Steps

1. Load `reproduction/epidemic-coverup-marked.sav` and unpause.
2. Hide the epidemic fax if it is showing.
3. Let nurses vaccinate the marked patients. Each vaccination queues a
   `CallCheckPointAction` on that nurse.
4. **Let at least one full day end.** `PlayerHospital:onEndDay` loops over all
   staff and calls `answerCall` on any who are idle, which reassigns them and
   replaces their current action.
5. Keep playing. The crash appears at the next day end after a nurse has both
   vaccinated someone and been reassigned to a room.

## Before the fix

The error dialog above, and the game stops responding.

## After the fix

No error. Nurses are reassigned between rooms at day end as normal.

## Why it happens

`sendStaffToRoom` did its two operations in the wrong order:

```lua
staff:setNextAction(room:createEnterAction(staff))                    -- ran first
CallsDispatcher.queueCallCheckpointAction(staff, CallsDispatcher.staffActionInterruptHandler)
```

`Humanoid:setNextAction` removes the actions it displaces and runs each
`on_remove` handler. A `CallCheckPointAction` only becomes `must_happen` once it
has **started**, so a checkpoint that is still queued is displaced, and its
handler runs.

If the displaced checkpoint carries the **default** handler, then
`CallsDispatcher.actionInterruptHandler` sets `humanoid.on_call = nil`. The
second line above then captures that nil, because `queueCallCheckpointAction`
reads `humanoid.on_call` when it builds the action.

The result is a checkpoint whose `call` is nil but whose `on_remove` is
`staffActionInterruptHandler`, which dereferences it. That checkpoint crashes the
game the next time it is displaced in turn — hence a second day end.

So the sequence is:

1. A nurse finishes a vaccination call, queuing a checkpoint with the default
   handler.
2. At day end she answers a room-staffing call.
3. `setNextAction` displaces that checkpoint, and its handler clears `on_call`.
4. The new checkpoint is queued holding no call.
5. A later displacement of that checkpoint crashes.

## Verifying without the in-game route

`CorsixTH/Luatest/spec/calls_dispatcher_spec.lua` covers the fix directly:

- the three *"without error when there is no call"* cases fail if the nil guards
  are removed;
- *"keeps the call on the checkpoint when it displaces an earlier checkpoint"*
  fails if the two lines in `sendStaffToRoom` are put back in the original order.

```
busted spec/calls_dispatcher_spec.lua
```

## A note on triggering it

This one is timing-dependent rather than deterministic. Any interruption between
a nurse vaccinating and her reaching the next action strands a call in the same
way, so picking nurses up and moving them around makes it far easier to hit. A
savegame captured immediately after a nurse has vaccinated someone would be a
sharper reproduction than playing forward from the cover-up start, but none is
committed here.
