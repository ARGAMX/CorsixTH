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
require("humanoid_action")
require("humanoid_actions.walk")
require("humanoid_actions.call_checkpoint")
require("calls_dispatcher")

local WalkAction = _G["WalkAction"]

describe("WalkAction.tileTime:", function()
  -- Staff:updateSpeed sets "fast" for a rested consultant and "normal" or
  -- "slow" otherwise. The epidemic code times a nurse's approach with this, so
  -- it has to agree with the figures action_walk_raw actually walks with.
  it("takes twice as long per tile for a fast humanoid", function()
    assert.equals(4, WalkAction.tileTime({speed = "fast"}))
  end)

  it("matches a patient for every other humanoid", function()
    assert.equals(8, WalkAction.tileTime({speed = "normal"}))
    assert.equals(8, WalkAction.tileTime({speed = "slow"}))
    assert.equals(8, WalkAction.tileTime({speed = nil}))
    assert.equals(8, WalkAction.tileTime({}))
  end)
end)

describe("WalkAction:truncatePath():", function()
  local function makeWalk(path_x, path_y, path_index)
    local action = WalkAction(5, 5)
    action.path_x = path_x
    action.path_y = path_y
    action.path_index = path_index
    return action
  end

  it("cuts the path back to the tile just reached", function()
    local action = makeWalk({1, 2, 3, 4, 5}, {1, 2, 3, 4, 5}, 2)

    action:truncatePath()

    -- Walking continues from index 2, so path[3] is the next tile and is gone.
    assert.same({1, 2}, action.path_x)
    assert.same({1, 2}, action.path_y)
  end)

  it("does nothing when the walk has no path yet", function()
    local action = makeWalk(nil, nil, 1)

    assert.has_no.errors(function()
      action:truncatePath()
    end)
  end)
end)

describe("WalkAction:setOnTileStep():", function()
  it("rejects anything that is not a function or nil", function()
    local action = WalkAction(5, 5)

    assert.has_error(function()
      action:setOnTileStep("not a function")
    end)
  end)

  it("stores the given function", function()
    local action = WalkAction(5, 5)
    local fn = function() end

    assert.equals(action, action:setOnTileStep(fn))
    assert.equals(fn, action.on_tile_step)
  end)
end)