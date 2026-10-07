--[[ Copyright (c) 2026 CorsixTH Development Team

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE. --]]

--[[ epidemic.lua was previously written off as untestable on the grounds that it
  pulls in the whole world. It does not: it only needs corsixth.require
  ("announcer") at load time, which the harness aliases to plain require. The
  load order below matters though, because each of these files subclasses the one
  before it and class.lua raises "Superclass not defined" if that order is
  broken.]]

require("class_test_base")
require("corsixth")

require("entity")
require("entities.humanoid")
require("humanoid_action")
require("humanoid_actions.walk")
require("humanoid_actions.vaccinate")
require("entities.humanoids.patient")
require("entities.humanoids.staff")
require("entities.humanoids.staff.nurse")
-- Needed because dropping an assigned call makes the nurse look for another one,
-- which constructs an AnswerCallAction.
require("humanoid_actions.answer_call")
require("calls_dispatcher")
require("epidemic")

local Epidemic = _G["Epidemic"]
local Nurse = _G["Nurse"]
local CallsDispatcher = _G["CallsDispatcher"]
local Patient = _G["Patient"]
local VaccinateAction = _G["VaccinateAction"]
local WalkAction = _G["WalkAction"]

-- The tile timings the interception arithmetic depends on: WalkAction.tileTime
-- gives 4 for a humanoid flagged "fast" and 8 for everybody else, so a nurse is
-- either patient-speed or exactly double it. The assertions below spell the
-- arithmetic out in those terms rather than hiding it behind constants.

--! A world with just enough surface for the vaccination decisions.
--!param distances table keyed "x,y" giving the path distance to that tile, or
--! nil for unreachable.
local function makeWorld(distances)
  return {
    getPathDistance = function(_, x1, y1, x2, y2)
      return distances[x2 .. "," .. y2]
    end,
    entity_map = {
      getAdjacentFreeTiles = function()
        return {}
      end,
    },
    map = {level_config = {gbv = {VacCost = 50}}},
  }
end

--! Distances on a corridor running east along y=1 from (1,1), so tile (n,1) is
--! n-1 steps from a nurse standing at (1,1). @param reachable how far east is
--! open; tiles beyond that report as unreachable.
local function corridorDistances(length, reachable)
  reachable = reachable or length
  return setmetatable({}, {
    __index = function(_, key)
      local n = tonumber(key:match("^(%d+),1$"))
      if not n or n > reachable then return nil end
      return n - 1
    end,
  })
end

--! An epidemic stub. Only the fields the functions under test read are present.
local function makeEpidemic(world)
  return setmetatable({world = world}, {__index = Epidemic})
end

--! A walking patient. @param speed optional, "fast" or nil for patient-speed.
local function makeWalkingPatient(x, y, path_x, path_y, path_index, speed)
  local action
  if path_x and path_x[#path_x] then
    action = WalkAction(path_x[#path_x], path_y[#path_y])
  else
    -- A walk whose pathfinding has not produced a route yet. WalkAction
    -- asserts on its coordinates, so build the bare shape instead.
    action = {name = "walk"}
    setmetatable(action, {__index = WalkAction})
  end
  action.path_x = path_x
  action.path_y = path_y
  action.path_index = path_index
  return setmetatable({
    tile_x = x,
    tile_y = y,
    speed = speed,
    marked_for_vaccination = true,
    getCurrentAction = function()
      return action
    end,
    getRoom = function()
      return nil
    end,
    removeVaccinationCandidateStatus = function()
    end,
    giveVaccinationCandidateStatus = function()
    end,
  }, {__index = Patient})
end

local function makeNurse(x, y, speed)
  return {
    tile_x = x,
    tile_y = y,
    speed = speed,
    on_call = nil,
    action_queue = {},
    setCallCompleted = function()
    end,
    setNextAction = function(self, action)
      self.current = action
    end,
    queueAction = function(self, action)
      self.action_queue[#self.action_queue + 1] = action
    end,
    setDynamicInfoText = function()
    end,
    getCurrentAction = function(self)
      return self.current
    end,
    getRoom = function()
      return nil
    end,
  }
end

-- The version this branch introduces, mirroring SAVEGAME_VERSION in app.lua.
-- The migration guard has to cover every save below it, so the boundary cases
-- are written as CURRENT_VERSION - 1 rather than a literal that goes stale at
-- the next bump. Every other case here uses a save from 267, which a guard of
-- `old < 268` also accepts, so without the boundary case the migration would
-- silently skip every save in between.
local CURRENT_VERSION = 270

describe("Epidemic:afterLoad, reservation migration:", function()
  -- The old vaccination paused the nurse and then ran the vaccine through a
  -- callback on that pause. That callback is gone, so a save taken during the
  -- pause loads it as nil and the vaccination is lost silently: the patient
  -- keeps their mark and the nurse keeps the reservation. A reserved patient is
  -- skipped by markedPatientsCallForVaccination and dropFromQueue never clears
  -- reserved_for, so they could never be vaccinated again. The migration releases
  -- any reservation with nothing left behind it.

  local function migrate(old, marked, pending_action, reserved_for_marker)
    local patient = {marked_for_vaccination = marked}
    local nurse = {action_queue = {}}
    if pending_action then
      nurse.action_queue[1] = setmetatable({patient = patient},
          {__index = VaccinateAction})
    end
    -- An explicit nil check rather than `or`: reserved_for is false on a fresh
    -- patient, and `false or x` would silently substitute the nurse.
    if reserved_for_marker ~= nil then
      patient.reserved_for = reserved_for_marker
    else
      patient.reserved_for = setmetatable(nurse, {__index = Nurse})
    end
    local logged = {}
    local self_ = setmetatable({
      infected_patients = {patient},
      world = {gameLog = function(_, msg)
        logged[#logged + 1] = msg
      end},
    }, {__index = Epidemic})

    self_:afterLoad(old, CURRENT_VERSION)
    return patient.reserved_for, logged
  end

  it("releases a reservation with no vaccination left to do", function()
    local reserved, logged = migrate(267, true, false)

    assert.is_nil(reserved)
    assert.equals(1, #logged)
  end)

  it("keeps a reservation whose vaccination is still queued", function()
    -- Releasing this one would send a second nurse for a patient a nurse is
    -- already on her way to.
    local reserved, logged = migrate(267, true, true)

    assert.is_not_nil(reserved)
    assert.equals(0, #logged)
  end)

  it("leaves an unmarked patient alone", function()
    -- Nothing to repair: the patient is not waiting for a vaccine, so the
    -- reservation is not stranded by the missing callback.
    local reserved, logged = migrate(267, false, false)

    assert.is_not_nil(reserved)
    assert.equals(0, #logged)
  end)

  it("migrates a save from the version immediately below", function()
    -- The boundary. Every other case here uses a much older save, so a guard
    -- set too low still passes them all while skipping every save in between -
    -- which is exactly what happens if SAVEGAME_VERSION moves and the guard
    -- does not move with it.
    local reserved, logged = migrate(CURRENT_VERSION - 1, true, false)

    assert.is_nil(reserved)
    assert.equals(1, #logged)
  end)

  it("leaves a patient alone when the save is already current", function()
    -- The guard. Without it every load would drop live reservations.
    local reserved, logged = migrate(CURRENT_VERSION, true, false)

    assert.is_not_nil(reserved)
    assert.equals(0, #logged)
  end)

  it("tolerates a reservation that is not a nurse", function()
    -- reserved_for is false on a fresh patient, so the loop must not assume a
    -- humanoid there or it would index nil on every load.
    local reserved, logged = migrate(267, true, false, false)

    assert.is_false(reserved)
    assert.equals(0, #logged)
  end)

  it("still applies the older migrations", function()
    -- The new block must not displace the two that were already here.
    local self_ = setmetatable({
      infected_patients = {},
      coverup_in_progress = true,
      world = {gameLog = function()
        end},
    }, {__index = Epidemic})

    self_:afterLoad(106, CURRENT_VERSION)

    assert.is_nil(self_.level_config)
    assert.is_true(self_.coverup_selected)
    assert.is_nil(self_.coverup_in_progress)
  end)
end)

describe("Epidemic:_getVaccinationInterceptTile:", function()
  -- A nurse and a patient walk at the same speed unless the nurse is flagged
  -- fast, so chasing a patient from behind never closes the gap. The nurse has
  -- to go on ahead to a tile she can reach first and wait there.
  --
  -- Everything is compared in ticks, not tiles. The first version of this
  -- compared tile counts and picked the smallest gap, which never fired for a
  -- nurse behind a patient on a straight route because the gap is constant.

  -- A straight route east from (1,1). Every tile is `steps` away from a nurse
  -- standing at (1,1).
  local function straightRoute(length)
    local path_x, path_y = {1}, {1}
    for i = 2, length do
      path_x[i] = i
      path_y[i] = 1
    end
    return path_x, path_y
  end

  it("returns nothing when the patient has no route yet", function()
    -- A walk whose pathfinding has not finished. Indexing it would be a crash on
    -- every nurse dispatched in the first tick of a walk.
    local patient = makeWalkingPatient(1, 1, {}, {}, nil)
    local epidemic = makeEpidemic(makeWorld({}))

    assert.is_nil(epidemic:_getVaccinationInterceptTile(makeNurse(1, 1), patient,
        patient:getCurrentAction()))
  end)

  it("gives a fast nurse a tile to go on ahead to", function()
    local path_x, path_y = straightRoute(6)
    local patient = makeWalkingPatient(1, 1, path_x, path_y, 1)
    local epidemic = makeEpidemic(makeWorld(corridorDistances(6)))
    local nurse = makeNurse(1, 1, "fast")

    local x, y, wait = epidemic:_getVaccinationInterceptTile(nurse, patient,
        patient:getCurrentAction())

    -- A fast nurse covers a tile in 4 ticks and the patient in 8, so she closes
    -- one tile for every two the patient covers. Tile (n,1) is n-1 steps away
    -- and the patient is 1 step along, so she qualifies from (3,1) on.
    assert.equals(6, x)
    assert.equals(1, y)
    -- (6,1) is 5 nurse steps = 20 ticks away; the patient needs 5 steps = 40.
    assert.equals(20, wait)
  end)

  it("gives a patient-speed nurse nothing, because the gap never closes", function()
    -- This is geometry, not a defect. A nurse walking at the patient's speed
    -- cannot catch one heading away down a straight corridor, so no tile
    -- qualifies and the caller falls back on walking up to the patient, which
    -- works once their walk ends at a bench or a queue.
    local path_x, path_y = straightRoute(6)
    local patient = makeWalkingPatient(1, 1, path_x, path_y, 1)
    local epidemic = makeEpidemic(makeWorld(corridorDistances(6)))
    local nurse = makeNurse(1, 1)

    local x, y = epidemic:_getVaccinationInterceptTile(nurse, patient,
        patient:getCurrentAction())

    assert.is_nil(x)
    assert.is_nil(y)
  end)

  it("picks the tile with the largest head start, not the nearest", function()
    -- Every qualifying tile works, so the one least sensitive to the timings
    -- being slightly out is the one with most time in hand.
    local path_x, path_y = straightRoute(6)
    local patient = makeWalkingPatient(1, 1, path_x, path_y, 1)
    local epidemic = makeEpidemic(makeWorld(corridorDistances(6)))
    local nurse = makeNurse(1, 1, "fast")

    local x, _, wait = epidemic:_getVaccinationInterceptTile(nurse, patient,
        patient:getCurrentAction())

    -- (3,1): 2 nurse steps = 8 ticks, patient 2 steps = 16, head start 8.
    -- (6,1): 5 nurse steps = 20, patient 5 steps = 40, head start 20.
    assert.equals(6, x)
    assert.equals(20, wait)
  end)

  it("skips a tile the nurse cannot reach", function()
    -- An unreachable candidate must be passed over rather than treated as
    -- distance zero, which would make a walled-off tile look like the best in
    -- the hospital.
    local path_x, path_y = straightRoute(4)
    local patient = makeWalkingPatient(1, 1, path_x, path_y, 1)
    -- Only (1,1) and (2,1) are open; (3,1) and (4,1) are walled off.
    local epidemic = makeEpidemic(makeWorld(corridorDistances(4, 2)))
    local nurse = makeNurse(1, 1, "fast")

    local x, y, wait = epidemic:_getVaccinationInterceptTile(nurse, patient,
        patient:getCurrentAction())

    -- (2,1) is 1 nurse step = 4 ticks, the patient 1 step = 8, head start 4.
    assert.equals(2, x)
    assert.equals(1, y)
    assert.equals(4, wait)
  end)

  it("stops looking a short way along the route", function()
    -- Each candidate costs a path search, so the lookahead is capped at eight
    -- tiles. Without the cap a long corridor would be searched end to end on
    -- every dispatch.
    local path_x, path_y = straightRoute(40)
    local patient = makeWalkingPatient(1, 1, path_x, path_y, 1)
    local queried = {}
    local world = makeWorld(setmetatable({}, {
      __index = function(_, key)
        queried[#queried + 1] = key
        local n = tonumber(key:match("^(%d+),1$"))
        if not n then return nil end
        return n - 1
      end,
    }))
    local epidemic = makeEpidemic(world)

    epidemic:_getVaccinationInterceptTile(makeNurse(1, 1, "fast"), patient,
        patient:getCurrentAction())

    assert.equals(8, #queried)
    for _, key in ipairs(queried) do
      assert.is_true(tonumber(key:match("^(%d+),1$")) <= 9)
    end
  end)
end)

describe("Epidemic:getBestVaccinationTile:", function()
  it("stands in front of a patient on a bench", function()
    -- The original vaccinates from the square the patient faces, so the tile in
    -- front of the bench is chosen rather than any adjacent one.
    local cases = {
      {direction = "north", dx = 0, dy = -1},
      {direction = "south", dx = 0, dy = 1},
      {direction = "east", dx = 1, dy = 0},
      {direction = "west", dx = -1, dy = 0},
    }
    for _, case in ipairs(cases) do
      local patient = {
        tile_x = 10,
        tile_y = 10,
        getCurrentAction = function()
          return {
            name = "use_object",
            object = {
              object_type = {id = "bench"},
              direction = case.direction,
            },
          }
        end,
      }
      local epidemic = makeEpidemic(makeWorld({}))

      local x, y = epidemic:getBestVaccinationTile(makeNurse(5, 5), patient)

      assert.equals(10 + case.dx, x)
      assert.equals(10 + case.dy, y)
    end
  end)

  it("ignores a non-bench object the patient is using", function()
    -- A patient on a bed or a machine is in a room, where vaccination does not
    -- happen, so the general tile finder takes over rather than the bench rule.
    local patient = {
      tile_x = 10,
      tile_y = 10,
      getCurrentAction = function()
        return {
          name = "use_object",
          object = {object_type = {id = "bed"}, direction = "north"},
        }
      end,
    }
    local epidemic = makeEpidemic(makeWorld({}))

    local x, y = epidemic:getBestVaccinationTile(makeNurse(5, 5), patient)

    assert.is_nil(x)
    assert.is_nil(y)
  end)

  it("takes the nearest reachable tile for a stationary patient", function()
    local patient = {
      tile_x = 10,
      tile_y = 10,
      getCurrentAction = function()
        return {name = "idle"}
      end,
    }
    local world = makeWorld({})
    world.entity_map.getAdjacentFreeTiles = function()
      return {{x = 11, y = 10}, {x = 10, y = 11}, {x = 9, y = 10}}
    end
    world.getPathDistance = function(_, x1, y1, x2, y2)
      if x2 == 11 and y2 == 10 then return 1 end
      if x2 == 10 and y2 == 11 then return 5 end
      return nil -- (9,10) is unreachable
    end
    local epidemic = makeEpidemic(world)

    local x, y = epidemic:getBestVaccinationTile(makeNurse(5, 5), patient)

    assert.equals(11, x)
    assert.equals(10, y)
  end)

  it("prefers an intercept tile over the patient's current square", function()
    -- The whole point of the interception: for a patient on the move, the tile
    -- further along their route beats standing where they are now.
    local path_x, path_y = {1, 2, 3, 4}, {1, 1, 1, 1}
    local patient = makeWalkingPatient(1, 1, path_x, path_y, 1)
    local epidemic = makeEpidemic(makeWorld(corridorDistances(4)))

    local x = epidemic:getBestVaccinationTile(makeNurse(1, 1, "fast"), patient)

    -- Candidates (2,1)..(4,1): nurse needs 4, 8 and 12 ticks, the patient 8, 16
    -- and 24, so head starts are 4, 8 and 12. The largest wins, which is the tile
    -- furthest along the route rather than the one nearest the patient.
    assert.equals(4, x)
  end)
end)

describe("Epidemic:reapproachVaccinationPatient:", function()
  it("gives up when the patient is inside a room", function()
    -- This guard is the fix for a regression: a patient walking through a door
    -- still reads as walking, so without it the re-approach kept re-engaging, the
    -- give-up path was never reached, and the reservation was held for the rest
    -- of the game. The original does not vaccinate inside a room either.
    local patient = makeWalkingPatient(1, 1, {1, 2}, {1, 1}, 1)
    patient.getRoom = function()
      return {room_info = {id = "ward"}}
    end
    -- Every tile reports reachable, so the only thing that can stop the nurse is
    -- the room guard itself.
    local world = makeWorld(setmetatable({}, {
      __index = function()
        return 1
      end,
    }))
  local epidemic = makeEpidemic(world)
  local nurse = makeNurse(1, 1, "fast")

  local reapproached = epidemic:reapproachVaccinationPatient(nurse, patient)

  assert.is_false(reapproached)
  assert.equals(0, #nurse.action_queue)
end)

  it("gives up when there is nowhere to stand", function()
    local patient = makeWalkingPatient(1, 1, {1, 2}, {1, 1}, 1)
    local epidemic = makeEpidemic(makeWorld({}))
    local nurse = makeNurse(1, 1, "fast")

    local reapproached = epidemic:reapproachVaccinationPatient(nurse, patient)

    assert.is_false(reapproached)
    assert.equals(0, #nurse.action_queue)
  end)

  it("aims again from where the nurse now stands", function()
    local patient = makeWalkingPatient(1, 1, {1, 2, 3}, {1, 1, 1}, 1)
    local world = makeWorld(corridorDistances(3))
    local epidemic = makeEpidemic(world)
    local nurse = makeNurse(1, 1, "fast")

    local reapproached = epidemic:reapproachVaccinationPatient(nurse, patient)

    assert.is_true(reapproached)
    -- A walk to the chosen tile, then the vaccination itself.
    assert.equals(2, #nurse.action_queue)
    local walk = nurse.action_queue[1]
    assert.equals("walk", walk.name)
    assert.is_true(walk.walking_to_vaccinate)
    assert.equals("vaccinate", nurse.action_queue[2].name)
    assert.equals(50, nurse.action_queue[2].vaccination_fee)
  end)

  it("wires the reach check into the walk it queues", function()
    -- watchForVaccinationPatient is module-local, so it is reached here through
    -- the walk that carries it. That callback is what lets a nurse who is
    -- closing from behind cut the walk short instead of arriving at a square the
    -- patient has already left.
    local patient = makeWalkingPatient(1, 1, {1, 2, 3}, {1, 1, 1}, 1)
    local world = makeWorld(corridorDistances(3))
    local epidemic = makeEpidemic(world)
    local nurse = makeNurse(1, 1, "fast")

    epidemic:reapproachVaccinationPatient(nurse, patient)

    assert.equals("function", type(nurse.action_queue[1].on_tile_step))
  end)
end)

describe("the walk's tile-step callback:", function()
  -- Reached through the walk that reapproachVaccinationPatient queues, since
  -- watchForVaccinationPatient itself is not exported. Each case drives the
  -- captured callback directly.
  local function captureCallback(nurse, patient)
    local epidemic = makeEpidemic(makeWorld(corridorDistances(3)))
    epidemic:reapproachVaccinationPatient(nurse, patient)
    return nurse.action_queue[1].on_tile_step
  end

  -- The callback truncates whatever getCurrentAction returns, so the count has
  -- to live on one stable table rather than a fresh closure per call.
  local function makeCallbackNurse()
    local state = {truncated = 0}
    local nurse = makeNurse(1, 1, "fast")
    nurse.getCurrentAction = function()
      return {
        truncatePath = function()
          state.truncated = state.truncated + 1
        end,
      }
    end
    return nurse, function()
      return state.truncated
    end
  end

  it("cuts the walk short when the patient comes into reach", function()
    local patient = makeWalkingPatient(2, 1, {1, 2, 3}, {1, 1, 1}, 1)
    local nurse, truncated = makeCallbackNurse()
    local callback = captureCallback(nurse, patient)
    nurse.on_call = {object = patient}

    callback(nurse)

    assert.equals(1, truncated())
  end)

  it("does nothing when the patient is still out of reach", function()
    local patient = makeWalkingPatient(9, 9, {1, 2, 3}, {1, 1, 1}, 1)
    local nurse, truncated = makeCallbackNurse()
    local callback = captureCallback(nurse, patient)
    nurse.on_call = {object = patient}

    callback(nurse)

    assert.equals(0, truncated())
  end)

  it("does nothing once the patient is vaccinated", function()
    local patient = makeWalkingPatient(2, 1, {1, 2, 3}, {1, 1, 1}, 1)
    patient.vaccinated = true
    local nurse, truncated = makeCallbackNurse()
    local callback = captureCallback(nurse, patient)
    nurse.on_call = {object = patient}

    callback(nurse)

    assert.equals(0, truncated())
  end)

  it("does nothing when the nurse is no longer on a call", function()
    -- The callback runs on every tile of every vaccination walk, including
    -- after the call has been dropped, so a missing on_call has to be tolerated.
    local patient = makeWalkingPatient(2, 1, {1, 2, 3}, {1, 1, 1}, 1)
    local nurse, truncated = makeCallbackNurse()
    local callback = captureCallback(nurse, patient)
    nurse.on_call = nil

    assert.has_no.errors(function()
      callback(nurse)
    end)
    assert.equals(0, truncated())
  end)

  it("does nothing when the patient has entered a room", function()
    -- Standing alongside is not enough. The original will not vaccinate inside
    -- a room, and truncating the walk here would send the nurse through the door
    -- after them.
    --
    -- The callback is captured first, with the patient still in a corridor,
    -- because a patient already in a room means no walk is queued at all.
    local patient = makeWalkingPatient(2, 1, {1, 2, 3}, {1, 1, 1}, 1)
    local nurse, truncated = makeCallbackNurse()
    local callback = captureCallback(nurse, patient)
    nurse.on_call = {object = patient}
    patient.getRoom = function()
      return {room_info = {id = "ward"}}
    end

    callback(nurse)

    assert.equals(0, truncated())
  end)
end)

--[[ Nothing tested this before. interruptVaccinationActions cleared call.assigned
  and nurse.on_call by hand and left the call in the dispatcher's queue, so the
  call looked free to findSuitableStaff and could be handed to a second nurse
  while the first was still walking to the patient. It also left nurse.on_call
  pointing at nothing, and CallsDispatcher.unassignCall asserts on_call == call.

  These use a real CallsDispatcher rather than a stub, because the defect was in
  the interaction with the queue: a stub that only recorded the call would pass
  while the call was still sitting in it. ]]
describe("Epidemic:interruptVaccinationActions:", function()
  --! A nurse that satisfies the `class.is(nurse, Nurse)` assertion at the top of
  --! interruptVaccinationActions. makeNurse returns a bare table, and class.is
  --! walks the __index chain, so the class goes on as the metatable index.
  local function makeRealNurse(x, y)
    return setmetatable(makeNurse(x, y), {__index = Nurse})
  end

  local function makeQueuedCall(patient, nurse)
    -- The shape callNurseForVaccination builds, keyed by patient so at most one
    -- vaccination call per patient exists.
    local call = {
      object = patient,
      key = "vaccinate",
      dispatcher = nil,
      assigned = nurse,
      dropped = nil,
      verification = function() return false end,
      priority = function() return 0 end,
      execute = function() end,
    }
    local dispatcher = CallsDispatcher({})
    -- findSuitableStaff scans world.entities for a Staff member when the call is
    -- not dropped, which is exactly the path the old code fell into. With the
    -- fix the call is dropped and this is never reached.
    -- Populated per-test with candidate nurses by the findSuitableStaff test.
    dispatcher.world = {entities = {}}
    call.dispatcher = dispatcher
    dispatcher.call_queue[patient] = {vaccinate = call}
    return call, dispatcher
  end

  it("removes the call from the dispatcher's queue", function()
    local patient = makeWalkingPatient(1, 1)
    local nurse = makeRealNurse(2, 1)
    local call, dispatcher = makeQueuedCall(patient, nurse)
    nurse.on_call = call
    local epidemic = makeEpidemic({dispatcher = dispatcher})

    epidemic:interruptVaccinationActions(nurse)

    -- This is the regression: the call used to stay in call_queue, which is what
    -- let findSuitableStaff hand it to a second nurse. dropFromQueue clears the
    -- keyed entry and leaves an empty table for the patient, not a nil one.
    assert.is_nil(dispatcher.call_queue[patient]["vaccinate"])
    assert.is_true(call.dropped)
  end)

  it("unreserves the patient so the call can be recreated", function()
    local patient = makeWalkingPatient(1, 1)
    patient.reserved_for = "sentinel"
    local nurse = makeRealNurse(2, 1)
    local call, dispatcher = makeQueuedCall(patient, nurse)
    nurse.on_call = call
    local epidemic = makeEpidemic({dispatcher = dispatcher})

    epidemic:interruptVaccinationActions(nurse)

    -- Epidemic:markedPatientsCallForVaccination keys on reserved_for, so this is
    -- what lets a fresh call be made for a patient who still needs vaccinating.
    assert.is_nil(patient.reserved_for)
  end)

  it("leaves nurse.on_call consistent, so a later unassign cannot assert", function()
    local patient = makeWalkingPatient(1, 1)
    local nurse = makeRealNurse(2, 1)
    local call, dispatcher = makeQueuedCall(patient, nurse)
    nurse.on_call = call
    local epidemic = makeEpidemic({dispatcher = dispatcher})

    epidemic:interruptVaccinationActions(nurse)

    assert.is_nil(nurse.on_call)
    -- unassignCall asserts this pairing, so on_call and assigned must be cleared
    -- together. With the old hand-clearing the call stayed queued with assigned
    -- already nil, so a second nurse could be given it while nurse.on_call still
    -- pointed at the call, and a later unassign of that call would assert.
    assert.is_nil(call.assigned)
    -- Nothing may reach unassignCall for it again, because assigned is now nil.
    -- Asserting that is the point; calling it would itself be the assert.
    assert.has_no.errors(function()
      dispatcher:dropFromQueue(patient, "vaccinate")
    end)
  end)

  it("marks the call dropped so findSuitableStaff will not re-hand it out", function()
    -- The precise mechanism of the bug, tested directly. findSuitableStaff
    -- returns early only for a dropped call, so with the old hand-clearing the
    -- call stayed queued, not dropped, and still looked assignable.
    local patient = makeWalkingPatient(1, 1)
    local nurse = makeRealNurse(2, 1)
    local call, dispatcher = makeQueuedCall(patient, nurse)
    nurse.on_call = call
    local epidemic = makeEpidemic({dispatcher = dispatcher})
    local reassigned = 0
    call.execute = function() reassigned = reassigned + 1 end
    -- A second nurse who would happily take this call on. With the old code she
    -- is found by findSuitableStaff because the call was never marked dropped.
    local second_nurse = makeRealNurse(3, 1)
    dispatcher.world.entities = {second_nurse}
    -- Acceptable to her, so findSuitableStaff would pick her if it got that far.
    call.verification = function() return true end

    epidemic:interruptVaccinationActions(nurse)
    dispatcher:findSuitableStaff(call)

    -- With the old code call.dropped was never set, so this reassigned the
    -- interrupted patient's call to a second nurse.
    assert.equals(0, reassigned)
  end)

  --[[ Picked up while walking to vaccinate, the nurse dropped straight back down
    and could not be repositioned. PickupAction must_happen, and
    Humanoid:setNextAction skips over a must_happen action at the head of the
    queue by marking it todo_interrupt and dispatching its handler;
    action_pickup_interrupt ends with finishAction, so she dropped.

    Every earlier test here called interruptVaccinationActions directly, so none of
    them had a real must_happen action at the head of the queue, and none could see
    this. ]]
  describe("with an action in progress at the head of the queue:", function()
    --! Give the nurse a real setNextAction. makeNurse stubs it, and the
    --! must_happen skip is the whole mechanism, so a stub cannot show it.
    local function nurseWithHead(head, call, dispatcher)
      local patient = makeWalkingPatient(1, 1)
      local nurse = makeRealNurse(2, 1)
      nurse.setNextAction = nil
      nurse.action_queue = {head}
      nurse.on_call = call
      call.object = patient
      call.assigned = nurse
      dispatcher.call_queue[patient] = {[call.key] = call}
      return nurse, makeEpidemic({dispatcher = dispatcher})
    end

    it("does not cancel a pickup that is interrupting the nurse", function()
      local finished = false
      local pickup = {
        name = "pickup",
        must_happen = true,
        uninterruptible = false,
        on_interrupt = function()
          finished = true
        end,
      }
      local dispatcher = CallsDispatcher({})
      dispatcher.world = {entities = {}}
      local nurse, epidemic = nurseWithHead(pickup, makeQueuedCall(
        makeWalkingPatient(1, 1), nil), dispatcher)
      nurse.on_call.object.reserved_for = nurse

      epidemic:interruptVaccinationActions(nurse)

      -- She must stay lifted: no AnswerCallAction behind the pickup, and the
      -- pickup's own interrupt handler must not have been dispatched.
      assert.is_false(finished)
      assert.equals(1, #nurse.action_queue)
      assert.equals(pickup, nurse.action_queue[1])
    end)

    it("still offers her another call for a plain walk interrupt", function()
      -- The counterpart to the pickup case, and the one my first guard broke: every
      -- started walk must_happen (walk.lua sets it in action_walk_start), and
      -- interruptVaccinationActions is reached from the walk's own interrupt
      -- handler, so the head is always a must_happen walk in the normal case. A
      -- guard on must_happen therefore suppressed the re-answer always, not just
      -- for pickups. Only a pickup is harmful, because only its interrupt handler
      -- finishes the action.
      local walk = {
        name = "walk",
        must_happen = true,
        uninterruptible = false,
        on_interrupt = function() end,
      }
      local dispatcher = CallsDispatcher({})
      dispatcher.world = {entities = {}}
      local nurse, epidemic = nurseWithHead(walk, makeQueuedCall(
        makeWalkingPatient(1, 1), nil), dispatcher)
      nurse.on_call.object.reserved_for = nurse

      epidemic:interruptVaccinationActions(nurse)

      -- She must be given an AnswerCallAction, or she stands idle until she
      -- happens to finish a meander.
      local names = {}
      for _i, a in ipairs(nurse.action_queue) do names[#names + 1] = a.name end
      assert.equals("answer_call", names[2])
    end)
  end)

  it("does nothing when the nurse is not on a call", function()
    local nurse = makeRealNurse(2, 1)
    local epidemic = makeEpidemic({dispatcher = CallsDispatcher()})

    assert.has_no.errors(function()
      epidemic:interruptVaccinationActions(nurse)
    end)
  end)
end)
