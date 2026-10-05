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