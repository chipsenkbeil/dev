--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local guards = require("@dev/board/guards")
local land = require("@dev/board/land")
local wiring = require("@dev/board/wiring")
local board_support = require("./board_support")

local STATE = { commit = ("a"):rep(40), change = "chg" }
local TICKER = "p/verifier/c1"

local function claimed_by(who, name)
    return { who = who, body = "dev-claim: by=" .. name }
end

test("tick guard and land agree on a shared credential", function()
    -- Judge each shape of claim history by land and by the tick guard, on one token name
    local cases = {
        { name = "no claim comment", claims = {}, shared = false },
        {
            name = "one claim",
            claims = { claimed_by("runner-token", "p/implementer/c1") },
            shared = true,
        },
        {
            name = "a lapsed claim that the same token made",
            claims = {
                claimed_by("runner-token", "p/implementer/old"),
                claimed_by("other-token", "p/implementer/c1"),
            },
            shared = true,
        },
        {
            name = "several claims on other tokens",
            claims = {
                claimed_by("a-token", "p/implementer/c1"),
                claimed_by("b-token", "p/implementer/c2"),
            },
            shared = false,
        },
    }
    for _, case in ipairs(cases) do
        -- Post the tick on the runner token after the claims
        local comments = table.clone(case.claims)
        comments[#comments + 1] =
            { who = "runner-token", body = "dev-tick: by=" .. TICKER .. " outcome=1" }
        local judged = land.shared_credentials(comments, STATE)
        local backend = board_support.fake({})
        backend.listed = case.claims
        function backend:whoami()
            return { name = "runner-token" }
        end

        -- Expect the guard to refuse exactly when land does, with the same sentence
        board_support.with_standing_token("verifier_token", true, function()
            local card = { id = board_support.ID_C }
            local refused = guards.tick_credential_refused(backend, card, TICKER, "1")
            eq(refused ~= nil, case.shared, case.name)
            eq(#judged > 0, case.shared, case.name)
            if refused then
                local claimant = judged[1].claimant
                eq(refused.message, land.shared_tick_text("1", TICKER, claimant, false))
                local landed = wiring.credential_problems(comments, STATE)[1]
                eq(landed, land.shared_tick_text("1", TICKER, claimant, true))
            end
        end)
    end
end)
