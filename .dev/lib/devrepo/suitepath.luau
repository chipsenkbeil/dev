--!nonstrict
-- Strict typing is adopted folder by folder.
local checks = require("@lib/devrepo/checks")
local fs = require("@dev/fs")

local M = {}

local NEAR_EDITS = 3

---Tell whether a word names a suite file or folder, as the other words are nextest's.
---@param word one word after `dev test`
---@return whether the word is a suite path
function M.is_path(word)
    local is_file = word:find("%.bats$") or word:find("%.sh$") or word:find("%.luau$")
    return word:find("/", 1, true) ~= nil or is_file ~= nil
end

---Pick the words that name a suite file or folder.
---@param words the words after `dev test`
---@return the suite paths among them
function M.paths(words)
    local paths = {}
    for _, word in ipairs(words) do
        if M.is_path(word) then
            paths[#paths + 1] = word
        end
    end
    return paths
end

---Drop a leading `./` and any trailing slashes from a suite path.
---@param path a suite path word
---@return the plain path
function M.clean(path)
    return (path:gsub("^%./", ""):gsub("/+$", ""))
end

local function distance(a, b)
    local prev = {}
    for j = 0, #b do
        prev[j] = j
    end
    for i = 1, #a do
        local row = { [0] = i }
        for j = 1, #b do
            local cost = if a:byte(i) == b:byte(j) then 0 else 1
            row[j] = math.min(prev[j] + 1, row[j - 1] + 1, prev[j - 1] + cost)
        end
        prev = row
    end
    return prev[#b]
end

---Find the suite file under `tests/` whose path is closest to a missing one.
---@param root absolute project root
---@param path the clean path that does not exist
---@return the closest suite path within a few edits, or nil
function M.nearest(root, path)
    local best, best_distance = nil, NEAR_EDITS + 1
    for _, file in ipairs(checks.find(root, { "tests" }, {})) do
        if M.is_path(file) then
            local d = distance(path, file)
            if d < best_distance then
                best, best_distance = file, d
            end
        end
    end
    return best
end

---Say that no suite sits at a path, with the closest suite when one is near.
---@param root absolute project root
---@param word the suite path as the caller wrote it
---@return the refusal sentence
function M.sentence(root, word)
    local near = M.nearest(root, M.clean(word))
    local hint = if near then ` Did you mean {near}?` else ""
    return `There is no suite at {word}.{hint}`
end

---Name the first suite path that does not exist in the working copy.
---@param root absolute project root
---@param words the words after `dev test`
---@return the refusal sentence, or nil when every path exists
function M.refusal(root, words)
    for _, word in ipairs(M.paths(words)) do
        if not fs.exists(fs.join(root, M.clean(word))) then
            return M.sentence(root, word)
        end
    end
    return nil
end

return M
