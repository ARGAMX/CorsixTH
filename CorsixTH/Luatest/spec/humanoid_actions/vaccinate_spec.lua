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
require("humanoid_actions.vaccinate")

local VaccinateAction = _G["VaccinateAction"]

describe("VaccinateAction.isInReach:", function()
  -- In the original game a nurse ends up in the same square as a patient who is
  -- on the move, so the rule covers the same square as well as an adjacent one.
  local function makePatient(x, y, room)
    return {
      tile_x = x,
      tile_y = y,
      getRoom = function()
        return room
      end,
    }
  end

  local function makeNurse(x, y, room)
    return {
      tile_x = x,
      tile_y = y,
      getRoom = function()
        return room
      end,
    }
  end

  it("reaches a patient in the same square", function()
    assert.is_true(VaccinateAction.isInReach(makePatient(10, 10), makeNurse(10, 10)))
  end)

  it("reaches a patient in any adjacent square", function()
    assert.is_true(VaccinateAction.isInReach(makePatient(10, 10), makeNurse(11, 10)))
    assert.is_true(VaccinateAction.isInReach(makePatient(10, 10), makeNurse(9, 10)))
    assert.is_true(VaccinateAction.isInReach(makePatient(10, 10), makeNurse(10, 11)))
    assert.is_true(VaccinateAction.isInReach(makePatient(10, 10), makeNurse(10, 9)))
  end)

  it("does not reach a patient two squares away", function()
    -- The results go through locals because the rule returns nothing at all when
    -- the squares are too far apart, and a bare call in the last argument
    -- position would then be truncated to zero values.
    local across = VaccinateAction.isInReach(makePatient(10, 10), makeNurse(12, 10))
    local diagonal = VaccinateAction.isInReach(makePatient(10, 10), makeNurse(11, 11))

    assert.is_falsy(across)
    assert.is_falsy(diagonal)
  end)

  it("does not reach a patient who is inside a room", function()
    local patient = makePatient(10, 10, {})
    local nurse = makeNurse(10, 10)

    assert.is_falsy(VaccinateAction.isInReach(patient, nurse))
  end)

  it("does not reach a patient from inside a room", function()
    local patient = makePatient(10, 10)
    local nurse = makeNurse(10, 10, {})

    assert.is_falsy(VaccinateAction.isInReach(patient, nurse))
  end)

  it("does not reach a patient whose position is not known", function()
    local patient = makePatient(nil, nil)
    local nurse = makeNurse(10, 10)

    assert.is_false(VaccinateAction.isInReach(patient, nurse))
  end)
end)

describe("VaccinateAction: the wait for a patient on the move", function()
  -- The nurse goes on ahead to a square the patient reaches later, so she has to
  -- stand waiting for them rather than turning away on arrival. Absent for a
  -- patient who is staying put, which is how an older savegame loads.
  it("records the ticks to wait for", function()
    local action = VaccinateAction(setmetatable({}, {__index = Patient}), 50, 24)

    assert.equals(24, action.wait_ticks)
  end)

  it("leaves the wait unset when none is given", function()
    local action = VaccinateAction(setmetatable({}, {__index = Patient}), 50)

    assert.is_nil(action.wait_ticks)
  end)
end)