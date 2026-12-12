--!nonstrict
-- Strict typing is adopted folder by folder.
local markdown = require("@dev/markdown")
local os = require("@dev/os")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

local function shape(source)
    local out = {}
    for _, event in markdown.parse(source) do
        out[#out + 1] = if event.tag then `{event.kind}:{event.tag}` else event.kind
    end
    return table.concat(out, " ")
end

check("parse of an empty text yields no event", function()
    assert(#markdown.parse("") == 0)
end)

check("parse wraps a heading's text and gives its level", function()
    local events = markdown.parse("## Steps\n")
    assert(shape("## Steps\n") == "start:heading text end:heading")
    assert(events[1].level == 2, tostring(events[1].level))
    assert(events[2].text == "Steps", tostring(events[2].text))
end)

check("parse tells a code span from text", function()
    local events = markdown.parse("a `b` c\n")
    assert(shape("a `b` c\n") == "start:paragraph text code text end:paragraph")
    assert(events[3].text == "b", tostring(events[3].text))
end)

check("parse nests strong and emphasis around their text", function()
    local want = "start:paragraph start:strong text end:strong text"
        .. " start:emphasis text end:emphasis end:paragraph"
    assert(shape("**a** *b*\n") == want, shape("**a** *b*\n"))
end)

check("parse numbers an ordered list and leaves a bullet list unnumbered", function()
    assert(markdown.parse("3. a\n")[1].first == 3)
    assert(markdown.parse("- a\n")[1].first == nil)
end)

check("parse leaves a tight list item with no paragraph and a loose one with", function()
    assert(shape("- a\n- b\n") == "start:list start:item text end:item start:item text end:item end:list")
    assert(
        shape("- a\n\n- b\n")
            == "start:list start:item start:paragraph text end:paragraph end:item"
                .. " start:item start:paragraph text end:paragraph end:item end:list"
    )
end)

check("parse marks an item that a blank line precedes", function()
    local spaced = {}
    for _, event in markdown.parse("- a\n\n- b\n- c\n") do
        if event.kind == "start" and event.tag == "item" then
            spaced[#spaced + 1] = tostring(event.spaced)
        end
    end
    assert(table.concat(spaced, ",") == "false,true,false", table.concat(spaced, ","))
end)

check("parse nests a list inside an item", function()
    local want = "start:list start:item text start:list start:item text end:item end:list end:item end:list"
    assert(shape("- a\n  - b\n") == want, shape("- a\n  - b\n"))
end)

check("parse gives a fenced code block its first info word and its lines as text", function()
    local events = markdown.parse("```luau extra\nx\n\ny\n```\n")
    assert(events[1].tag == "code_block" and events[1].lang == "luau", tostring(events[1].lang))
    local body = {}
    for i = 2, #events - 1 do
        assert(events[i].kind == "text", events[i].kind)
        body[#body + 1] = events[i].text
    end
    assert(table.concat(body) == "x\n\ny\n", table.concat(body, "|"))
    assert(events[#events].kind == "end" and events[#events].tag == "code_block")
end)

check("parse gives an indented or bare code block no language", function()
    assert(markdown.parse("```\nx\n```\n")[1].lang == nil)
    assert(markdown.parse("    x\n")[1].lang == nil)
end)

check("parse puts a table's header cells straight under the head and lists the alignments", function()
    local source = "| a | b |\n|:--|--:|\n| 1 | 2 |\n"
    local events = markdown.parse(source)
    local want = "start:table start:table_head start:table_cell text end:table_cell"
        .. " start:table_cell text end:table_cell end:table_head start:table_row"
        .. " start:table_cell text end:table_cell start:table_cell text end:table_cell"
        .. " end:table_row end:table"
    assert(shape(source) == want, shape(source))
    local align = events[1].align
    assert(#align == 2 and align[1] == "left" and align[2] == "right")
end)

check("parse keeps an escaped pipe, also inside a code span, within one cell", function()
    local events = markdown.parse("| a | b |\n|---|---|\n| x\\|y | `p\\|q` |\n")
    local texts = {}
    for _, event in events do
        if event.kind == "text" or event.kind == "code" then
            texts[#texts + 1] = event.text
        end
    end
    assert(table.concat(texts) == "abx|yp|q", table.concat(texts, ","))
end)

check("parse reports raw html in a line as html text", function()
    local events = markdown.parse("see <name> here\n")
    local html = {}
    for _, event in events do
        if event.kind == "html" then
            html[#html + 1] = event.text
        end
    end
    assert(#html == 1 and html[1] == "<name>", table.concat(html, ","))
end)

check("parse reports a link's target and an image's source", function()
    local link = markdown.parse("[a](https://x.test/y)\n")[2]
    assert(link.tag == "link" and link.url == "https://x.test/y")
    local image = markdown.parse("![a](p.png)\n")[2]
    assert(image.tag == "image" and image.url == "p.png")
end)

check("parse reports a rule and the two line breaks", function()
    assert(shape("a\nb\n") == "start:paragraph text soft_break text end:paragraph")
    assert(shape("a  \nb\n") == "start:paragraph text hard_break text end:paragraph")
    assert(shape("---\n") == "rule")
end)

check("parse raises on text that is not UTF-8", function()
    local ok, err = pcall(markdown.parse, "\255")
    assert(not ok)
    assert(tostring(err):lower():find("utf-8", 1, true), tostring(err))
end)

if failed then
    os.exit(1)
end
