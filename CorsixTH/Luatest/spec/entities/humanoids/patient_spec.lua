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
require("entities.humanoids.patient")
require("humanoid_action")
require("humanoid_actions.spawn")

-- epidemic.lua pulls in the whole game world when it loads, so it is not
-- required here. The decision under test is reached through
-- Patient:canBeTargetedForVaccination, which epidemic.lua delegates to, and
-- the call it guards is reproduced below by hand.
local Patient = _G["Patient"]

describe("Patient:canBeTargetedForVaccination", function()
  -- A patient is described to the decision by its current action only, so a
  -- stub with just that is enough. Using a stub also keeps the test from
  -- depending on how a real patient is put together.
  local function makePatient(current_action)
    local patient = {
      getCurrentAction = function()
        return current_action
      end,
    }
    setmetatable(patient, {__index = Patient})
    return patient
  end

  local function use_object(object_type_id)
    return {name = "use_object", object = {object_type = {id = object_type_id}}}
  end

  it("allows a patient who is walking", function()
    local patient = makePatient({name = "walk"})

    assert.is_true(patient:canBeTargetedForVaccination())
  end)

  it("allows a patient who is idle", function()
    local patient = makePatient({name = "idle"})

    assert.is_true(patient:canBeTargetedForVaccination())
  end)

  it("allows a patient who is queuing", function()
    local patient = makePatient({name = "queue"})

    assert.is_true(patient:canBeTargetedForVaccination())
  end)

  it("allows a patient who is seeking a room", function()
    local patient = makePatient({name = "seek_room"})

    assert.is_true(patient:canBeTargetedForVaccination())
  end)

  it("allows a patient sitting on a bench", function()
    local patient = makePatient(use_object("bench"))

    assert.is_true(patient:canBeTargetedForVaccination())
  end)

  it("refuses a patient using anything other than a bench", function()
    local patient = makePatient(use_object("bed"))

    assert.is_false(patient:canBeTargetedForVaccination())
  end)

  it("refuses a patient who is meandering between walks", function()
    -- MeanderAction queues a walk in front of itself, so a wandering patient
    -- reads as walking while it moves. The gap between walks is not a point a
    -- nurse can meet the patient on.
    local patient = makePatient({name = "meander"})

    assert.is_false(patient:canBeTargetedForVaccination())
  end)

  it("refuses a patient being taken to their room", function()
    local patient = makePatient({name = "pickup"})

    assert.is_false(patient:canBeTargetedForVaccination())
  end)

  it("refuses a patient who has been cured and is leaving", function()
    -- Their mark is cleared on the way out, but the refusal also holds if they
    -- are marked again, so that a nurse never sets off after them.
    local patient = makePatient({name = "walk"})
    patient.going_home = true

    assert.is_false(patient:canBeTargetedForVaccination())
  end)

  it("refuses a patient who is dying", function()
    local patient = makePatient({name = "idle"})
    patient.going_to_die = true

    assert.is_false(patient:canBeTargetedForVaccination())
  end)

  it("refuses a dead patient", function()
    local patient = makePatient({name = "idle"})
    patient.dead = true

    assert.is_false(patient:canBeTargetedForVaccination())
  end)
end)

-- A patient is described to these decisions by a handful of fields, so a stub
-- keeps the tests independent of how a real patient is put together. The Patient
-- class is on its index chain so that its methods resolve.
local function makePatientStub(current_action)
  local patient = {
    getCurrentAction = function()
      return current_action
    end,
  }
  setmetatable(patient, {__index = Patient})
  return patient
end

describe("Patient:goHome clears the vaccination mark:", function()
  -- A cured patient kept their vaccination mark while walking out of the
  -- hospital, and the epidemic made a fresh call for them on each of its ticks,
  -- so nurses followed them off the premises.
  --
  -- goHome itself pulls in the hospital, the dispatcher and the despawn path, so
  -- it is stubbed out around the parts that matter here.
  it("takes the mark off a patient being sent home cured", function()
    local dropped = false
    local patient = makePatientStub({name = "walk"})
    patient.going_home = false
    patient.waiting = 1
    patient.marked_for_vaccination = true
    patient.vaccination_candidate = false
    patient.vaccinated = false
    patient.hospital = {
      updateCuredCounts = function()
      end,
      updatePercentages = function()
      end,
      checkEmergencyOver = function()
      end,
    }
    patient.world = {
      spawn_points = {{x = 1, y = 1}, {x = 2, y = 2}},
      dispatcher = {dropFromQueue = function()
        dropped = true
      end},
    }
    patient.setMood = function()
    end
    patient.changeAttribute = function()
    end
    patient.setDynamicInfoText = function()
    end
    patient.unregisterCallbacks = function()
    end
    patient.getRoom = function()
      return nil
    end
    -- goHome ends by queueing a despawn, which needs a live action queue and a
    -- world to spawn into. Nothing here is about the vaccination mark.
    patient.setNextAction = function()
    end

    patient:goHome("cured")

    assert.is_false(patient.marked_for_vaccination)
    assert.is_true(patient.going_home)
    assert.is_true(dropped)
  end)
end)

describe("Patient:afterLoad:", function()
  -- A patient on their way out used to keep their vaccination mark. goHome now
  -- takes it off, but a patient already part-way out when the game was saved
  -- does not go through goHome again, so the mark has to come off on load.
  --
  -- afterLoad itself pulls in the dynamic info and the action queue, so those
  -- parts are stubbed out around the part being tested.
  local function makeLoadingPatient()
    local patient = makePatientStub({name = "walk"})
    patient.going_home = true
    patient.marked_for_vaccination = true
    patient.vaccination_candidate = true
    patient.vaccinated = false
    patient.active_moods = {}
    patient.action_queue = {}
    patient.updateDynamicInfo = function()
    end
    return patient
  end

  it("takes the mark off a patient leaving, from an older save", function()
    local patient = makeLoadingPatient()

    patient:afterLoad(269, 270)

    assert.is_false(patient.marked_for_vaccination)
    assert.is_false(patient.vaccination_candidate)
  end)

  it("leaves a patient staying in the hospital alone", function()
    local patient = makeLoadingPatient()
    patient.going_home = false

    patient:afterLoad(269, 270)

    assert.is_true(patient.marked_for_vaccination)
  end)

  it("leaves a patient alone when the save is already current", function()
    local patient = makeLoadingPatient()

    patient:afterLoad(270, 270)

    assert.is_true(patient.marked_for_vaccination)
  end)
end)

describe("Patient:clearVaccinationMark:", function()
  it("takes the mark off a marked patient", function()
    local patient = makePatientStub({name = "walk"})
    patient.marked_for_vaccination = true
    patient.vaccination_candidate = true
    patient.vaccinated = false
    local cleared = false
    patient.removeAnyEpidemicStatus = function()
      cleared = true
    end

    patient:clearVaccinationMark()

    assert.is_false(patient.marked_for_vaccination)
    assert.is_false(patient.vaccination_candidate)
    assert.is_true(cleared)
  end)

  it("leaves an already vaccinated patient marked as vaccinated", function()
    local patient = makePatientStub({name = "idle"})
    patient.marked_for_vaccination = false
    patient.vaccinated = true
    patient.removeAnyEpidemicStatus = function()
    end

    patient:clearVaccinationMark()

    assert.is_true(patient.vaccinated)
  end)
end)

describe("Epidemic:markedPatientsCallForVaccination", function()
  -- Reproduces the guard in epidemic.lua over a stub patient, so that the
  -- behaviour the epidemic relies on is covered even though epidemic.lua
  -- itself cannot be loaded here. Keep this in step with
  -- Epidemic:markedPatientsCallForVaccination.
  local function callsMadeFor(patient, dispatcher)
    local calls = {}
    dispatcher.callNurseForVaccination = function(_, p)
      calls[#calls + 1] = p
    end
    if patient.marked_for_vaccination and not patient.reserved_for and
        patient:canBeTargetedForVaccination() then
      dispatcher:callNurseForVaccination(patient)
    end
    return calls
  end

  local function makePatient(overrides)
    local patient = {
      marked_for_vaccination = true,
      reserved_for = false,
      getCurrentAction = function()
        return {name = "walk"}
      end,
    }
    setmetatable(patient, {__index = Patient})
    for key, value in pairs(overrides or {}) do
      patient[key] = value
    end
    return patient
  end

  it("calls a nurse for a marked patient who is walking", function()
    local patient = makePatient()
    local dispatcher = {}

    local calls = callsMadeFor(patient, dispatcher)

    assert.equals(1, #calls)
    assert.equals(patient, calls[1])
  end)

  it("does not call a nurse for an unmarked patient", function()
    local patient = makePatient({marked_for_vaccination = false})
    local dispatcher = {}

    local calls = callsMadeFor(patient, dispatcher)

    assert.equals(0, #calls)
  end)

  it("does not call a second nurse for a patient already reserved", function()
    local patient = makePatient({reserved_for = {}})
    local dispatcher = {}

    local calls = callsMadeFor(patient, dispatcher)

    assert.equals(0, #calls)
  end)
end)