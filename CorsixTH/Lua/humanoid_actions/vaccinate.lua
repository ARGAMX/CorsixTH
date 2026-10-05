--[[ Copyright (c) 2013 William "sadger" Gatens

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
of the Software, and to permit persons to whom the Software is furnished to do
so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE. --]]

class "VaccinateAction" (HumanoidAction)

---@type VaccinateAction
local VaccinateAction = _G["VaccinateAction"]

-- Vaccinate action constructor for a nurse.
--!param patient (Patient) Patient to vaccinate.
--!param fee Amount of money to pay.
--!param wait_ticks Optional. Ticks to stand waiting for the patient to reach
-- the square the nurse has gone on ahead to. Absent when the nurse is walking
-- up to a patient who is staying put.
function VaccinateAction:VaccinateAction(patient, fee, wait_ticks)
  assert(class.is(patient, Patient), "Invalid value for parameter 'patient'")
  assert(type(fee) == "number", "Invalid value for parameter 'fee'")

  self:HumanoidAction("vaccinate")
  self.patient = patient -- Patient to vaccinate.
  self.vaccination_fee = fee -- Money to get from the patient.
  self.wait_ticks = wait_ticks -- Ticks to wait for a patient on the move.
  self:setMustHappen(true)
end

local function is_in_adjacent_square(patient, nurse)
  local x1, y1 = patient.tile_x, patient.tile_y
  local x2, y2 = nurse.tile_x, nurse.tile_y

  if not x1 or not x2 or not y1 or not y2 then
    return false
  end

  -- Determine if they are in the same square, or an adjacent one. A nurse
  -- vaccinating a patient who is on the move ends up in the same square as
  -- them, so allow for that as well as standing beside them.
  local x_diff = math.abs(x1-x2)
  local y_diff = math.abs(y1-y2)
  if (x_diff + y_diff <= 1) then
  -- And neither of them are in a room so must be outside
   return (not patient:getRoom() and not nurse:getRoom())
  end
end
-- Registered apart from the definition above so that the test suite can call it,
-- as it replaces permanent with a stub returning a placeholder.
permanent"vacc_adjacent_square"(is_in_adjacent_square)

--! Whether the patient is close enough for this nurse to vaccinate them.
--!
--! Exposed on the class so that the epidemic code can apply the same rule while
--! the nurse is still walking towards them, instead of keeping a second copy of
--! it that could drift out of step with this one.
--!param patient (Patient) the patient to be vaccinated.
--!param nurse (Nurse) the nurse performing the vaccination.
--!return (boolean) true if the nurse can vaccinate them from where they stand.
function VaccinateAction.isInReach(patient, nurse)
  return is_in_adjacent_square(patient, nurse)
end

local find_face_direction = permanent"vacc_find_face_direction"(
function(nurse, patient)
  local nx, ny = nurse.tile_x, nurse.tile_y
  local px, py = patient.tile_x, patient.tile_y

  local x_diff = px - nx
  local y_diff = py - ny

  if x_diff == 1 then
    return "east"
  elseif x_diff == -1 then
    return "west"
  elseif y_diff == -1 then
    return "north"
  elseif y_diff == 1 then
    return "south"
  end
end)


local interrupt_vaccination = permanent"action_interrupt_vaccination"(
function(_, humanoid)
  local epidemic = humanoid.hospital.epidemic
  epidemic:interruptVaccinationActions(humanoid)
  humanoid:setTimer(1, humanoid.finishAction)
end)


local function vaccinate(action, nurse)
  assert(class.is(nurse, Nurse))

  local patient = action.patient

  if is_in_adjacent_square(nurse,patient) then
    -- Vaccinate on contact rather than after the nurse has stood still for a
    -- moment. A patient who is on the move carries straight on walking while
    -- the nurse pauses, so doing it the other way round loses them: by the
    -- time the nurse moved, the patient had left the square.
    patient:setVaccinatedStatus()
    patient.hospital:spendMoney(action.vaccination_fee, _S.transactions.vaccination)
    patient:updateDynamicInfo()

    -- The nurse then stands still for a while.
    local face_direction = find_face_direction(nurse,patient)
    nurse:queueAction(IdleAction():setDirection(face_direction):setCount(5)
        :setOnInterrupt(interrupt_vaccination):setMustHappen(true))
    CallsDispatcher.queueCallCheckpointAction(nurse)
    nurse:queueAction(AnswerCallAction())

  else
    -- The nurse may have been sent to a square the patient reaches later on,
    -- having deliberately got there first so as to meet them on the way. Wait
    -- them out rather than turning away and losing them. One wait only: the
    -- retry is queued without a wait, so this cannot repeat.
    local wait_ticks = action.wait_ticks
    if wait_ticks and wait_ticks > 0 then
      nurse:queueAction(IdleAction():setCount(wait_ticks)
          :setMustHappen(true))
      nurse:queueAction(VaccinateAction(patient, action.vaccination_fee))
      nurse:finishAction()
      return
    end

    -- The patient moved on between the nurse setting off and arriving. If they
    -- are still walking, aim again from where the nurse is now instead of
    -- giving up, since a nurse and a patient walking towards each other pass
    -- each other on the way and the first target is a square they have already
    -- left. @see Epidemic:reapproachVaccinationPatient
    local reapproached = false
    local epidemic = nurse.hospital and nurse.hospital.epidemic
    if epidemic and patient:getCurrentAction().name == "walk" then
      reapproached = epidemic:reapproachVaccinationPatient(nurse, patient)
    end

    if not reapproached then
      patient:removeVaccinationCandidateStatus()
      -- Drop it they may not even be the vacc candidate anymore
      nurse:setCallCompleted()
      patient.reserved_for = nil
      nurse:queueAction(MeanderAction())
    end
  end
  nurse:finishAction()
end

return vaccinate

