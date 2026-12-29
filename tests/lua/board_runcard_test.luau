--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local guards = require("@dev/board/guards")
local runcard = require("@dev/board/runcard")
local board_support = require("./board_support")
local as_agent = board_support.as_agent
local fake = board_support.fake

local AGENT = "dev/runner/2dfac56f"

local function deps(find_card)
    return {
        dispatch = function()
            return { output = "" }
        end,
        add = function()
            return { output = "added 2dfac56f" }
        end,
        find_card = find_card,
        card_line = function(card: board.Card)
            return card.id
        end,
        name_chars = 80,
    }
end

test("a run whose started card is not found again returns a failure with a message", function()
    -- Start a run as a named agent on a board that finds no card after the add
    local result
    as_agent(AGENT, function()
        local backend = fake({})
        backend.stages = board.stages()
        result = runcard.run(
            backend,
            { orders = "Clear the board" },
            deps(function()
                return nil, nil
            end)
        )
    end)

    -- Expect a message and the failure code
    ok(result.message and result.message:find("not found again", 1, true), result.message)
    eq(result.code, guards.FAILURE)
end)

test("a run whose started card lookup fails returns the lookup's failure", function()
    -- Start a run on a board whose lookup refuses with its own message
    local result
    as_agent(AGENT, function()
        local backend = fake({})
        backend.stages = board.stages()
        result = runcard.run(
            backend,
            { orders = "Clear the board" },
            deps(function()
                return nil, { message = "The board is down.", code = guards.FAILURE }
            end)
        )
    end)

    -- Expect the lookup's own message, not the fallback
    eq(result.message, "The board is down.")
    eq(result.code, guards.FAILURE)
end)
