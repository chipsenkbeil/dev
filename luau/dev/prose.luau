--!strict

---The mechanical prose rules applied to Markdown and commit text.
---
---The checker holds every word list: the banned phrases, gate words, reason words, vague recency
---words, attribution lines and the past-tense verbs of a commit subject sit in the tables below, so
---a change to what it flags is a change to this file. The voice rules name each rule, and
---the checker enforces the ones a machine can decide without judgement.
local M = {}

---Kinds of text the checks tell apart.
export type Kind = "markdown" | "commit"

---Names of the rules, as the voice rules state them.
export type RuleName =
    "em dash"
    | "semicolon"
    | "banned phrase"
    | "gate word"
    | "reason word"
    | "as reason"
    | "vague recency"
    | "contrast frame"
    | "bold header"
    | "fence gloss"
    | "attribution"
    | "subject period"
    | "subject tense"
    | "subject case"

---One place where a text breaks a mechanical prose rule.
export type Hit = {
    ---one-based line number
    line: number,
    ---the rule that matched
    rule: RuleName,
    ---the text that broke the rule
    text: string,
}

type Rule = {
    ---the rule the check enforces
    name: RuleName,
    ---the text of the first break in a line of prose, nil when the line is clean
    find: (line: string) -> string?,
}

---Names of the rules by constant.
local RULE_NAMES: { [string]: RuleName } = {
    EM_DASH = "em dash",
    SEMICOLON = "semicolon",
    BANNED_PHRASE = "banned phrase",
    GATE_WORD = "gate word",
    REASON_WORD = "reason word",
    AS_REASON = "as reason",
    VAGUE_RECENCY = "vague recency",
    CONTRAST_FRAME = "contrast frame",
    BOLD_HEADER = "bold header",
    FENCE_GLOSS = "fence gloss",
    ATTRIBUTION = "attribution",
    SUBJECT_PERIOD = "subject period",
    SUBJECT_TENSE = "subject tense",
    SUBJECT_CASE = "subject case",
}
M.Rule = RULE_NAMES

local EM_DASH = "\u{2014}"
local EN_DASH = "\u{2013}"
local ROBOT = "\u{1F916}"
local CURLY_APOSTROPHE = "\u{2019}"

---Phrases that pad prose.
local BANNED_PHRASES = {
    "it is important to note",
    "it's worth noting",
    "keep in mind",
    "that said",
    "to be fair",
    "feel free",
    "make sure to",
    "arguably",
    "additionally",
    "furthermore",
    "moreover",
    "overall",
    "in summary",
    "in short",
    "ultimately",
    "notably",
    "importantly",
    "we recommend",
    "serves as",
    "stands as",
    "functions as",
    "boasts",
    "delve",
}
---Words of the gate family.
local GATE_WORDS = { "gate", "gates", "gated", "gating", "gatekeep" }
---Words that give a reason.
local REASON_WORDS = { "because", "since", "so that" }
---First words after a comma and as that make it no reason.
local AS_NOT_REASON: { [string]: boolean } = {
    a = true,
    an = true,
    ["in"] = true,
    well = true,
    per = true,
    with = true,
    shown = true,
    described = true,
    noted = true,
    above = true,
    below = true,
    ["for"] = true,
    is = true,
    one = true,
    seconds = true,
    parallel = true,
    suggestions = true,
    knowledge = true,
}
---Verbs in an as clause that make it a reference.
local AS_REFERENCE_WORDS: { [string]: boolean } = {
    ["do"] = true,
    does = true,
    says = true,
    describes = true,
    states = true,
    allows = true,
    prints = true,
    written = true,
    ruled = true,
}
---Last words of an as clause that make it an example.
local AS_STRANDED: { [string]: boolean } = { beside = true, with = true }
---Words after a reference verb that keep the as clause a hit.
local AS_NEGATED: { [string]: boolean } = { ["not"] = true, nothing = true }
---Contractions that are no possessive in an as clause.
local AS_CONTRACTIONS: { [string]: boolean } = {
    ["it's"] = true,
    ["that's"] = true,
    ["he's"] = true,
    ["she's"] = true,
    ["there's"] = true,
}
---Words that point at a time or a size with no number.
local RECENCY_WORDS = { "recent", "recently", "newer", "significantly", "much faster" }
---Patterns for the start of an attribution trailer.
local ATTRIBUTION_LEADS = { "^co%-authored%-by:", "^claude%-session:" }
---Phrases that attribute a commit to a tool.
local ATTRIBUTION_PHRASES = { "generated with", ROBOT }
---Patterns for a bolded lead-in on a bullet or a line.
local BOLD_HEADER_PATTERNS = {
    "^%s*[-*+]%s+%*%*[^*]+:%*%*",
    "^%s*[-*+]%s+%*%*[^*]+%*%*:",
    "^%s*%d+[.)]%s+%*%*[^*]+:%*%*",
    "^%s*%d+[.)]%s+%*%*[^*]+%*%*:",
    "^%s*%*%*[^*]+:%*%*",
    "^%s*%*%*[^*]+%*%*:",
    "^%s*[-*+]%s+%*%*[^*]+%*%*%s*%([^()]*%):",
    "^%s*%d+[.)]%s+%*%*[^*]+%*%*%s*%([^()]*%):",
    "^%s*%*%*[^*]+%*%*%s*%([^()]*%):",
}
---Verbs that a commit subject must not open with.
local PAST_TENSE_VERBS = {
    added = true,
    adds = true,
    fixed = true,
    fixes = true,
    removed = true,
    removes = true,
    updated = true,
    updates = true,
}
---File names that hold commit text.
local COMMIT_FILES = { COMMIT_EDITMSG = true }
---File name endings that mark commit text.
local COMMIT_EXTENSIONS = { ".commit", ".jjdescription" }
---Pattern for the scissors line that ends commit text.
local SCISSORS = "^# %-+ >8"

---Name the kind of text a file holds from its path.
function M.kind_of(path: string): Kind
    local name = path:match("([^/]*)$") or path
    if COMMIT_FILES[name] then
        return "commit"
    end
    for _, extension in COMMIT_EXTENSIONS do
        if name:sub(-#extension) == extension then
            return "commit"
        end
    end
    return "markdown"
end

local function lines_of(text: string): { string }
    local lines: { string } = {}
    for line in text:gmatch("([^\n]*)\n") do
        lines[#lines + 1] = line
    end
    local rest = text:match("([^\n]+)$")
    if rest then
        lines[#lines + 1] = rest
    end
    return lines
end

local function blank(span: string): string
    return (" "):rep(#span)
end

local function mask_code(line: string, open: boolean): (string, boolean)
    local out = ""
    local rest = line
    while rest ~= "" do
        local tick = rest:find("`", 1, true)
        if open then
            if tick == nil then
                return out .. blank(rest), true
            end
            out ..= blank(rest:sub(1, tick))
            rest = rest:sub(tick + 1)
            open = false
        else
            if tick == nil then
                return out .. rest, false
            end
            out ..= rest:sub(1, tick - 1) .. " "
            rest = rest:sub(tick + 1)
            open = true
        end
    end
    return out, open
end

local function prose_of(line: string, open: boolean): (string, boolean)
    local text, still_open = mask_code(line, open)
    text = text:gsub('"[^"]*"', blank)
    text = text:gsub("https?://%S+", blank)
    text = text:gsub("&[%w#]+;", blank)
    return text, still_open
end

local function escape(word: string): string
    return (word:gsub("%p", "%%%0"))
end

local function lowered_of(text: string): string
    return (text:lower():gsub(CURLY_APOSTROPHE, "'"))
end

local function words_finder(words: { string }): (line: string) -> string?
    local patterns: { string } = {}
    for _, word in words do
        patterns[#patterns + 1] = `%f[%w]{escape(word)}%f[%W]`
    end
    return function(line: string): string?
        local lowered = lowered_of(line)
        for _, pattern in patterns do
            local first, last = lowered:find(pattern)
            if first ~= nil and last ~= nil then
                return lowered:sub(first, last)
            end
        end
        return nil
    end
end

local function names_example(clause: string, before: string): boolean
    local words = {}
    for word in clause:gmatch("%S+") do
        words[#words + 1] = (word:gsub("%p+$", ""))
    end
    for index, word in words do
        if AS_REFERENCE_WORDS[word] and not AS_NEGATED[words[index + 1]] then
            return true
        end
    end
    if AS_STRANDED[words[#words]] then
        return true
    end
    if #words == 2 and words[1]:sub(-2) == "'s" and not AS_CONTRACTIONS[words[1]] then
        return true
    end
    local _, opened = before:gsub("%(", "")
    local _, closed = before:gsub("%)", "")
    return opened > closed
end

local function as_reason(line: string): string?
    local lowered = lowered_of(line)
    local start = 1
    while true do
        local first, last = lowered:find(",%s+as%s+", start)
        if first == nil or last == nil then
            return nil
        end
        local clause = lowered:match("^[^%.%?!,]*", last + 1) or ""
        local head = clause:match("^(%S+)")
        local _, word_count = clause:gsub("%S+", "")
        if
            head ~= nil
            and AS_NOT_REASON[head] == nil
            and word_count >= 2
            and not names_example(clause, lowered:sub(1, first))
        then
            return lowered:sub(first + 1, last) .. clause:gsub("%s+$", "")
        end
        start = last + 1
    end
end

local function dash(line: string): string?
    for _, mark in { EM_DASH, EN_DASH } do
        if line:find(mark, 1, true) then
            return mark
        end
    end
    return nil
end

local function semicolon(line: string): string?
    if line:find(";", 1, true) then
        return ";"
    end
    return nil
end

local function contrast(line: string): string?
    local lowered = lowered_of(line)
    local just = lowered:find("%f[%w]not just%f[%W]")
    if just ~= nil and lowered:find("%f[%w]but%f[%W]", just) then
        return "not just ... but"
    end
    local only = lowered:find("%f[%w]not only%f[%W]")
    if only ~= nil and lowered:find("%f[%w]but also%f[%W]", only) then
        return "not only ... but also"
    end
    return nil
end

local function bold_header(line: string): string?
    for _, pattern in BOLD_HEADER_PATTERNS do
        local found = line:match(pattern)
        if found ~= nil then
            return found
        end
    end
    return nil
end

local PROSE_RULES: { Rule } = {
    { name = RULE_NAMES.EM_DASH, find = dash },
    { name = RULE_NAMES.SEMICOLON, find = semicolon },
    { name = RULE_NAMES.BANNED_PHRASE, find = words_finder(BANNED_PHRASES) },
    { name = RULE_NAMES.GATE_WORD, find = words_finder(GATE_WORDS) },
    { name = RULE_NAMES.REASON_WORD, find = words_finder(REASON_WORDS) },
    { name = RULE_NAMES.AS_REASON, find = as_reason },
    { name = RULE_NAMES.VAGUE_RECENCY, find = words_finder(RECENCY_WORDS) },
    { name = RULE_NAMES.CONTRAST_FRAME, find = contrast },
    { name = RULE_NAMES.BOLD_HEADER, find = bold_header },
}

local function attribution(line: string): string?
    local lowered = lowered_of(line)
    for _, pattern in ATTRIBUTION_LEADS do
        local found = lowered:match(pattern)
        if found ~= nil then
            return found
        end
    end
    for _, phrase in ATTRIBUTION_PHRASES do
        if lowered:find(phrase, 1, true) then
            return phrase
        end
    end
    return nil
end

local function fence_of(line: string): string?
    return line:match("^%s*(```+)") or line:match("^%s*(~~~+)")
end

local function scan_fences(lines: { string }): ({ boolean }, { number })
    local in_code: { boolean } = {}
    local closers: { number } = {}
    local open: string? = nil
    for index, line in lines do
        local fence = fence_of(line)
        if open == nil then
            in_code[index] = fence ~= nil
            open = fence
        else
            in_code[index] = true
            local closes = fence ~= nil
                and fence:sub(1, 1) == open:sub(1, 1)
                and #fence >= #open
                and line:match("^%s*[`~]+%s*$") ~= nil
            if closes then
                closers[#closers + 1] = index
                open = nil
            end
        end
    end
    return in_code, closers
end

local function is_prose(line: string): boolean
    local trimmed = line:match("^%s*(.-)%s*$") or ""
    if trimmed == "" then
        return false
    end
    return trimmed:find("^[#>|<%-%*%+]") == nil and trimmed:find("^%d+[.)]%s") == nil
end

local function next_filled(lines: { string }, after: number): number?
    for index = after + 1, #lines do
        if lines[index]:find("%S") then
            return index
        end
    end
    return nil
end

local function fence_glosses(
    lines: { string },
    in_code: { boolean },
    closers: { number }
): { number }
    local found: { number } = {}
    for _, closer in closers do
        local first = next_filled(lines, closer)
        if first == nil or in_code[first] or not is_prose(lines[first]) then
            continue
        end
        local last = first
        while lines[last + 1] ~= nil and lines[last + 1]:find("%S") and not in_code[last + 1] do
            last += 1
        end
        local after = next_filled(lines, last)
        local intro = after ~= nil and in_code[after] and fence_of(lines[after]) ~= nil
        if not intro then
            found[#found + 1] = first
        end
    end
    return found
end

local function subject_hits(subject: string, add: (rule: RuleName, found: string) -> ())
    local prefixed = subject:match("^%l+%b()!?:%s*(.*)$") or subject:match("^%l+!?:%s*(.*)$")
    local clause = prefixed or subject
    if prefixed ~= nil and prefixed:find("^%u") then
        add(RULE_NAMES.SUBJECT_CASE, prefixed:match("^%S+") or prefixed)
    end
    if subject:find("%.%s*$") then
        add(RULE_NAMES.SUBJECT_PERIOD, ".")
    end
    local verb = (clause:match("^(%a+)") or ""):lower()
    if PAST_TENSE_VERBS[verb] then
        add(RULE_NAMES.SUBJECT_TENSE, verb)
    end
end

---Find every place where a text breaks a mechanical prose rule, in line order.
---
---A fenced code block, an inline code span, a double-quoted span, a URL and a Markdown block
---quote are never checked. An inline code span runs across a line break and ends at a blank
---line. A commit text skips its `#` comment lines and everything under a scissors line.
function M.check(text: string, kind: Kind): { Hit }
    -- Find the lines inside a code fence
    local lines = lines_of(text)
    local in_code, closers = scan_fences(lines)

    -- Find the prose lines that gloss a closing fence
    local gloss_lines: { [number]: boolean } = {}
    if kind == "markdown" then
        for _, line in fence_glosses(lines, in_code, closers) do
            gloss_lines[line] = true
        end
    end

    -- Check every line that is neither code nor quoted
    local hits: { Hit } = {}
    local subject_seen = false
    local span_open = false
    for index, line in lines do
        if kind == "commit" and line:find(SCISSORS) then
            break
        end
        if in_code[index] or line:find("^%s*>") or (kind == "commit" and line:sub(1, 1) == "#") then
            span_open = false
            continue
        end
        if line:find("%S") == nil then
            span_open = false
        end

        local function add(rule: RuleName, found: string)
            hits[#hits + 1] = { line = index, rule = rule, text = found }
        end
        local is_subject = kind == "commit" and not subject_seen and line:find("%S") ~= nil
        subject_seen = subject_seen or is_subject
        local prose
        prose, span_open = prose_of(line, span_open)

        for _, rule in PROSE_RULES do
            local found = rule.find(prose)
            if found ~= nil then
                add(rule.name, found)
            end
        end
        if gloss_lines[index] then
            add(RULE_NAMES.FENCE_GLOSS, line:match("^%s*(.-)%s*$") or line)
        end
        if kind == "commit" then
            local found = attribution(prose)
            if found ~= nil then
                add(RULE_NAMES.ATTRIBUTION, found)
            end
            if is_subject then
                subject_hits(line, add)
            end
        end
    end
    return hits
end

return M
