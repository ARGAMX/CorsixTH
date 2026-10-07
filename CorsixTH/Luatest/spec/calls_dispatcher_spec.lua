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
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE. --]]

require("class_test_base")
require("corsixth")

require("entity")
require("entities.humanoid")
require("entities.humanoids.staff.nurse")
require("humanoid_action")
require("humanoid_actions.call_checkpoint")
require("calls_dispatcher")

local CallsDispatcher = _G["CallsDispatcher"]
local Nurse = _G["Nurse"]

describe("checkpoint actions with no call:", function()
  -- CallCheckPointAction allows a nil call, so the code that consumes one has to
  -- cope. A checkpoint carrying nil reached setNextAction in game and took the
  -- timer handler down with it.

  local function makeHumanoid()
    return {
      on_call = nil,
      world = {dispatcher = {
        findSuitableStaff = function()
        end,
        callForStaff = function()
        end,
      }},
    }
  end

  it("completes without error when there is no call", function()
    assert.has_no.errors(function()
      CallsDispatcher.onCheckpointCompleted(nil)
    end)
  end)

  it("uses the default interrupt handler without error when there is no call",
    function()
      local humanoid = makeHumanoid()
      local action = {call = nil}

      assert.has_no.errors(function()
        CallsDispatcher.actionInterruptHandler(action, humanoid)
      end)
    end)

  it("uses the staff interrupt handler without error when there is no call",
    function()
      local humanoid = makeHumanoid()
      local action = {call = nil}

      assert.has_no.errors(function()
        CallsDispatcher.staffActionInterruptHandler(action, humanoid)
      end)
    end)
end)

describe("CallsDispatcher.sendStaffToRoom:", function()
  -- sendStaffToRoom replaced the staff member's current action before queuing
  -- its checkpoint. setNextAction runs the on_remove handler of the actions it
  -- displaces, and the default handler clears humanoid.on_call, so the
  -- checkpoint was queued holding no call and took the game down the next time
  -- that action was displaced in turn.
  it("keeps the call on the checkpoint when it displaces an earlier checkpoint",
    function()
      local call = {key = "staff"}
      local queued = {}

      local room = {
        createEnterAction = function()
          return {name = "enter_room"}
        end,
        onHumanoidLeave = function()
        end,
        onHumanoidEnter = function()
        end,
        room_info = {name = "Surgery"},
      }

      local staff = {
        on_call = call,
        action_queue = {},
        world = {dispatcher = {
          findSuitableStaff = function()
          end,
          callForStaff = function()
          end,
        }},
        getRoom = function()
          return nil
        end,
        setDynamicInfoText = function()
        end,
      }
      call.assigned = staff

      function staff:queueAction(action)
        queued[#queued + 1] = action
        table.insert(self.action_queue, action)
        return action
      end

      -- Models Humanoid:setNextAction: skip actions which must happen, then
      -- remove the rest from that index onwards, running each on_remove.
      function staff:setNextAction(action)
        local queue = self.action_queue
        local i = 1
        while queue[i] and queue[i].must_happen do
          i = i + 1
        end
        for j = #queue, i, -1 do
          local removed = queue[j]
          queue[j] = nil
          if removed and removed.on_remove then
            removed.on_remove(removed, staff)
          end
        end
        queue[i] = action
      end

      -- An earlier checkpoint, from a vaccination for instance, still holding
      -- an assigned call and using the default handler.
      staff.action_queue = {
        {name = "call_checkpoint", call = call,
         on_remove = CallsDispatcher.actionInterruptHandler},
      }

      -- sendStaffToRoom ends by setting a dynamic info string, which wants a
      -- real string rather than the test table. Swap in just enough of one.
      local saved_staff = _S.dynamic_info.staff
      _S.dynamic_info.staff = {actions = {heading_for = "heading for %s"}}
      CallsDispatcher.sendStaffToRoom(room, staff)
      _S.dynamic_info.staff = saved_staff

      local checkpoint
      for _, action in ipairs(queued) do
        if action.name == "call_checkpoint" then
          checkpoint = action
        end
      end

      assert.is_not_nil(checkpoint)
      assert.equals(call, checkpoint.call)
    end)
end)

describe("CallsDispatcher.verifyStaffForVaccination:", function()
  -- Both parties are described to the check by a handful of fields, so stubs
  -- keep the test independent of how a real nurse or patient is built. The
  -- nurse stub needs the Nurse class on its index chain for class.is to
  -- recognise it.
  local function makeNurse(x, y, overrides)
    local nurse = {
      tile_x = x,
      tile_y = y,
      isIdle = function()
        return true
      end,
      getRoom = function()
        return nil
      end,
    }
    setmetatable(nurse, {__index = Nurse})
    for key, value in pairs(overrides or {}) do
      nurse[key] = value
    end
    return nurse
  end

  local function makePatient(x, y, overrides)
    local patient = {
      tile_x = x,
      tile_y = y,
      marked_for_vaccination = true,
      vaccinated = false,
      getRoom = function()
        return nil
      end,
    }
    for key, value in pairs(overrides or {}) do
      patient[key] = value
    end
    return patient
  end

  it("accepts a nurse for a patient still waiting to be vaccinated", function()
    local patient = makePatient(10, 10)
    local nurse = makeNurse(12, 10)

    assert.is_true(CallsDispatcher.verifyStaffForVaccination(patient, nurse))
  end)

  it("refuses a patient who has already been vaccinated", function()
    -- A nurse interrupted before reporting the call done, for instance by being
    -- picked up, leaves the call in the queue. Answering it again would
    -- vaccinate the patient a second time.
    local patient = makePatient(10, 10, {vaccinated = true})
    local nurse = makeNurse(12, 10)

    assert.is_false(CallsDispatcher.verifyStaffForVaccination(patient, nurse))
  end)

  it("refuses a patient who is no longer marked", function()
    local patient = makePatient(10, 10, {marked_for_vaccination = false})
    local nurse = makeNurse(12, 10)

    assert.is_false(CallsDispatcher.verifyStaffForVaccination(patient, nurse))
  end)

  it("refuses a nurse who is busy", function()
    local patient = makePatient(10, 10)
    local nurse = makeNurse(12, 10, {isIdle = function()
      return false
    end})

    assert.is_false(CallsDispatcher.verifyStaffForVaccination(patient, nurse))
  end)

  it("refuses a patient who is inside a room", function()
    local patient = makePatient(10, 10, {getRoom = function()
      return {}
    end})
    local nurse = makeNurse(12, 10)

    assert.is_false(CallsDispatcher.verifyStaffForVaccination(patient, nurse))
  end)

  it("accepts a nurse from the far side of the hospital", function()
    -- Any nurse may answer a vaccination call; getPriorityForVaccination
    -- decides which one, preferring the closest. A radius here meant a marked
    -- patient was ignored whenever no nurse happened to be nearby.
    local patient = makePatient(10, 10)
    local nurse = makeNurse(80, 60)

    assert.is_true(CallsDispatcher.verifyStaffForVaccination(patient, nurse))
  end)

  it("refuses a patient whose position is not known yet", function()
    local patient = makePatient(nil, nil)
    local nurse = makeNurse(12, 10)

    assert.is_false(CallsDispatcher.verifyStaffForVaccination(patient, nurse))
  end)

  it("refuses a nurse whose position is not known yet", function()
    local patient = makePatient(10, 10)
    local nurse = makeNurse(nil, nil)

    assert.is_false(CallsDispatcher.verifyStaffForVaccination(patient, nurse))
  end)
end)
--[[ Both priority functions are scored on path distance, so a nurse went to
  whichever room or patient happened to be closer, and a marked patient was only
  vaccinated when no room was nearer. The original game does the opposite: with
  marked patients waiting, nurses vaccinate them in the corridors first. ]]
describe("CallsDispatcher vaccination call priority:", function()

  --! A nurse at |nurse_at| with the given fatigue, in the world at |world|.
  local function makeNurseAt(world, nurse_at, fatigue, in_room)
    return setmetatable({
      tile_x = nurse_at[1],
      tile_y = nurse_at[2],
      fatigue = fatigue or 0,
      world = world,
      getAttribute = function(self, name)
        return name == "fatigue" and self.fatigue or 0
      end,
      getRoom = function()
        return in_room
      end,
    }, {__index = _G["Nurse"]})
  end

  --! A patient the nurse is |patient_dist| away from along the corridor.
  local function makePatientAt(world, patient_at)
    return {tile_x = patient_at[1], tile_y = patient_at[2], world = world}
  end

  --! A room the nurse is |room_dist| away from, with |queue_size| waiting.
  local function makeRoomAt(world, room_at, queue_size, emergency, attribute)
    return {
      getEntranceXY = function()
        return room_at[1], room_at[2]
      end,
      door = {queue = {
        reportedSize = function()
          return queue_size
        end,
        hasEmergencyPatient = function()
          return emergency or false
        end,
      }},
      world = world,
      attribute = attribute,
    }
  end

  -- Distances keyed "x,y", so the nurse's own position can be a neighbour of
  -- either the room or the patient.
  local function corridorWorld(distances)
    return {getPathDistance = function(_, x1, y1, x2, y2)
      return distances[x2 .. "," .. y2]
    end}
  end

  it("beats an ordinary room even when the room is closer", function()
    -- Nurse at (1,1). Room one step away, patient four steps away. Before the
    -- bias the room won on distance; the original sends her to the patient.
    local world = corridorWorld({["2,1"] = 1, ["5,1"] = 4})
    local nurse = makeNurseAt(world, {1, 1})
    local patient = makePatientAt(world, {5, 1})
    local room = makeRoomAt(world, {2, 1}, 2)

    local vaccinate = CallsDispatcher.getPriorityForVaccination(patient, nurse)
    local go_to_room = CallsDispatcher.getPriorityForRoom(room, "Doctor", nurse)

    assert.is_true(vaccinate < go_to_room)
  end)

  it("beats a room with a long queue and a very tired nurse", function()
    -- The largest discount an ordinary room can give: 10 waiting (50), a nurse at
    -- fatigue 1 (-40) who is wandering (-50), against a distant patient.
    local world = corridorWorld({["2,1"] = 1, ["21,1"] = 20})
    local nurse = makeNurseAt(world, {1, 1}, 1, nil)
    local patient = makePatientAt(world, {21, 1})
    local room = makeRoomAt(world, {2, 1}, 10)

    local vaccinate = CallsDispatcher.getPriorityForVaccination(patient, nurse)
    local go_to_room = CallsDispatcher.getPriorityForRoom(room, "Doctor", nurse)

    assert.is_true(vaccinate < go_to_room)
  end)

  it("still loses to a room with an emergency patient waiting", function()
    -- Option B, agreed with the developer: a marked patient must not make a
    -- nurse walk past an emergency. hasEmergencyPatient gives -200000.
    local world = corridorWorld({["2,1"] = 1, ["21,1"] = 20})
    local nurse = makeNurseAt(world, {1, 1}, 1, nil)
    local patient = makePatientAt(world, {21, 1})
    local room = makeRoomAt(world, {2, 1}, 1, true)

    local vaccinate = CallsDispatcher.getPriorityForVaccination(patient, nurse)
    local go_to_room = CallsDispatcher.getPriorityForRoom(room, "Doctor", nurse)

    assert.is_true(go_to_room < vaccinate)
  end)

  it("still loses to a room needing a Researcher, Psychiatrist or Surgeon", function()
    -- Those rooms take -100000, so a specialist-only room is not starved either.
    local world = corridorWorld({["2,1"] = 1, ["21,1"] = 20})
    local nurse = makeNurseAt(world, {1, 1}, 1, nil)
    local patient = makePatientAt(world, {21, 1})
    local room = makeRoomAt(world, {2, 1}, 1, false, "Researcher")

    local vaccinate = CallsDispatcher.getPriorityForVaccination(patient, nurse)
    local go_to_room = CallsDispatcher.getPriorityForRoom(room, "Researcher", nurse)

    assert.is_true(go_to_room < vaccinate)
  end)

  it("still prefers the nearer of two marked patients", function()
    -- The bias must not flatten the existing "closest nurse/patient" preference.
    local world = corridorWorld({["3,1"] = 2, ["9,1"] = 8})
    local nurse = makeNurseAt(world, {1, 1})
    local near = makePatientAt(world, {3, 1})
    local far = makePatientAt(world, {9, 1})

    assert.is_true(
      CallsDispatcher.getPriorityForVaccination(near, nurse)
        < CallsDispatcher.getPriorityForVaccination(far, nurse))
  end)

  it("still penalises a nurse who cannot reach the patient", function()
    -- nil_penalty must still be able to lose to a reachable patient.
    local world = corridorWorld({["3,1"] = 2})
    local nurse = makeNurseAt(world, {1, 1})
    local reachable = makePatientAt(world, {3, 1})
    local unreachable = makePatientAt(world, {50, 1})

    assert.is_true(
      CallsDispatcher.getPriorityForVaccination(reachable, nurse)
        < CallsDispatcher.getPriorityForVaccination(unreachable, nurse))
  end)
end)
