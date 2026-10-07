require("class_test_base")
require("corsixth")
require("utility")

-- Order matters: the class hierarchy is defined from the bottom up, and room
-- before calls_dispatcher, which calls it.
require("entity")
require("entities.humanoid")
require("humanoid_action")
require("humanoid_actions.walk")
require("humanoid_actions.call_checkpoint")
require("entities.humanoids.staff")
require("entities.humanoids.staff.nurse")
require("room")
require("calls_dispatcher")

local CallsDispatcher = _G["CallsDispatcher"]

--[[ A room needing one doctor got a crowd of free doctors converging on it, and
  when several rooms had patients queued they all converged on one room. Only on
  the #3017 branch; master is clean.

  The cause is the order #3017 gave the two lines of the else branch of
  sendStaffToRoom. It queues the call checkpoint and then calls setNextAction,
  intending to capture the call before setNextAction can clear it. But queueAction
  appends to the end of the queue, and setNextAction replaces the first slot that is
  not must_happen, removing everything after it. A checkpoint only becomes
  must_happen when it *starts*, so the checkpoint just queued is not protected: the
  setNextAction on the very next line removes it and runs its on_remove, which is
  staffActionInterruptHandler.

  That handler unassigns the call. The call is not dropped, only unassigned, so it
  stays in call_queue with assigned = nil. Two consequences follow, and together
  they are the crowd:

    * getMissingStaff only counts staff already inside the room, so the room still
      reports itself one doctor short and the handler's own callForStaff re-requests
      staff. That request does not create a second call, because enqueue sees the
      key Doctor1 is already queued and returns early. It is a no-op.

    * The call is left in the queue unassigned, and the doctor walking to the room
      has had on_call cleared, so isIdle reports him free again. Every other idle
      doctor now reaches answerCall, finds this same unassigned call, and walks to
      the same room. Whichever arrives first takes it; the rest keep finding it
      queued and unassigned. Hence several calls all converging on one room.

  Master's order is right and #3017's capture is right, but not in that sequence:
  master runs setNextAction before the checkpoint is queued, so the checkpoint
  survives. Reading the call into a local first gives #3017 its capture without
  disturbing the queue order. ]]
describe("A room needing one doctor:", function()
  local function makeRoom()
    return {
      onHumanoidLeave = function() end,
      onHumanoidEnter = function() end,
      createEnterAction = function() return {name = "walk"} end,
      room_info = {name = "Surgery"},
    }
  end

  --! A dispatcher counting how many times staff are requested for the room.
  local function makeDispatcher(room)
    local dispatcher = setmetatable({
      call_queue = {[room] = {}},
      change_callback = {},
      calls_for_room = 0,
    }, {__index = CallsDispatcher})
    dispatcher.callForStaff = function(self)
      self.calls_for_room = self.calls_for_room + 1
    end
    return dispatcher
  end

  --! A doctor whose setNextAction models Humanoid:setNextAction: skip over
  --! actions which must happen, then remove the rest from that index onwards,
  --! running each on_remove. The real method wants TheApp.humanoid_actions, which
  --! is not loaded here; this is the same model calls_dispatcher_spec uses.
  local function makeDoctor(dispatcher)
    local doctor = {
      on_call = nil,
      action_queue = {},
      world = {dispatcher = dispatcher},
      tile_x = 1, tile_y = 1,
      getRoom = function() return nil end,
      setDynamicInfoText = function() end,
      isIdle = function() return true end,
      fulfillsCriterion = function() return true end,
      isLeaving = function() return false end,
    }
    function doctor:queueAction(action)
      self.action_queue[#self.action_queue + 1] = action
      return self
    end
    function doctor:setNextAction(action)
      local queue = self.action_queue
      local i = 1
      while queue[i] and queue[i].must_happen do
        i = i + 1
      end
      for j = #queue, i, -1 do
        local removed = queue[j]
        queue[j] = nil
        if removed and removed.on_remove then
          removed.on_remove(removed, self)
        end
      end
      queue[i] = action
    end
    return doctor
  end

  local function setup()
    local room = makeRoom()
    local dispatcher = makeDispatcher(room)
    local doctor = makeDoctor(dispatcher)
    local call = {key = "Doctor1", object = room, assigned = nil, dropped = false}
    dispatcher.call_queue[room] = {Doctor1 = call}
    doctor.on_call = call
    call.assigned = doctor
    return room, doctor, call, dispatcher
  end

  local function withDynamicInfo(fn)
    local saved = _S.dynamic_info.staff
    _S.dynamic_info.staff = {actions = {heading_for = "heading for %s"}}
    local ok, err = pcall(fn)
    _S.dynamic_info.staff = saved
    assert(ok, err)
  end

  it("keeps the call assigned to the doctor walking to it", function()
    -- The regression. The checkpoint queued by sendStaffToRoom must not be
    -- displaced by the setNextAction on the next line, because displacing it runs
    -- staffActionInterruptHandler and leaves the call queued but unassigned.
    local room, doctor, call, dispatcher = setup()

    withDynamicInfo(function()
      CallsDispatcher.sendStaffToRoom(room, doctor)
    end)

    assert.equals(doctor, call.assigned)
    assert.equals(call, doctor.on_call)
    assert.equals(0, dispatcher.calls_for_room)
  end)

  it("keeps the checkpoint in the doctor's action queue", function()
    -- The checkpoint has to survive to be run when the doctor arrives. If it is
    -- displaced, the call is never completed and never dropped from the queue.
    local room, doctor = setup()

    withDynamicInfo(function()
      CallsDispatcher.sendStaffToRoom(room, doctor)
    end)

    local checkpoint
    for _i, a in ipairs(doctor.action_queue) do
      if a.name == "call_checkpoint" then checkpoint = a end
    end
    assert.is_not_nil(checkpoint)
    assert.is_not_nil(checkpoint.call)
    assert.equals("Doctor1", checkpoint.call.key)
  end)

  it("queues the walk into the room before the checkpoint", function()
    -- Queue order: the walk into the room, then the checkpoint which completes the
    -- call on arrival. Master produces this order and it must be preserved, so a
    -- checkpoint is never left in front of the action it is meant to follow.
    local room, doctor = setup()

    withDynamicInfo(function()
      CallsDispatcher.sendStaffToRoom(room, doctor)
    end)

    assert.equals(2, #doctor.action_queue,
      "the checkpoint was displaced, so the queue is only the walk")
    assert.equals("walk", doctor.action_queue[1].name)
    assert.equals("call_checkpoint", doctor.action_queue[2].name)
  end)

  it("gives the checkpoint a call even if setNextAction clears on_call", function()
    -- What #3017 fixed. setNextAction can remove an earlier checkpoint whose
    -- handler clears staff.on_call, so reading the call before setNextAction runs
    -- is what keeps this checkpoint from carrying none. Without the read-first the
    -- crash #3017 reported returns.
    local room, doctor, call, dispatcher = setup()
    local displaced = {
      name = "call_checkpoint",
      call = {key = "Other", assigned = doctor, object = room, dropped = false},
      on_remove = CallsDispatcher.actionInterruptHandler,
    }
    -- A queue whose first entry is an earlier checkpoint on another call, so
    -- setNextAction displaces it and its handler clears doctor.on_call.
    doctor.action_queue = {displaced}
    dispatcher.world = {entities = {}}

    withDynamicInfo(function()
      CallsDispatcher.sendStaffToRoom(room, doctor)
    end)

    assert.is_nil(doctor.on_call) -- cleared by the displaced checkpoint
    local checkpoint
    for _i, a in ipairs(doctor.action_queue) do
      if a.name == "call_checkpoint" then checkpoint = a end
    end
    assert.is_not_nil(checkpoint)
    assert.is_not_nil(checkpoint.call, "checkpoint captured no call")
    assert.equals(call, checkpoint.call)
    assert.equals("Doctor1", checkpoint.call.key)
  end)

  it("does not double-assign when a second doctor answers the same call", function()
    -- The crowd. With the call left queued and unassigned, any idle doctor finds
    -- it in answerCall and walks to the room as well. Both doctors then converge on
    -- a room that needed one, and both believe they own the call.
    local room, doctor, call, dispatcher = setup()
    local second = makeDoctor(dispatcher)
    local converging = {doctor}

    withDynamicInfo(function()
      CallsDispatcher.sendStaffToRoom(room, doctor)
    end)

    -- Model answerCall: a free staff member takes the best queued call. It skips a
    -- call that already has an assignee scoring at least as well, so it only walks
    -- to the room if the call was left unassigned.
    if not call.assigned then
      call.assigned = second
      second.on_call = call
      converging[#converging + 1] = second
    end

    assert.equals(1, #converging,
      "a second idle doctor was sent to a room that already had one")
  end)
end)
