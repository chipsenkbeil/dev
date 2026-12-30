--!strict
local command = require("@dev/command")
local help = require("@dev/help")
local registry = require("@dev/registry")

return command({
    summary = "Write each built-in command's help as a markdown page in generated/commands",
    long = [[
Renders the help of every visible built-in command from its spec, without the project and global
layers, and writes one `generated/commands/NAME.md` for each. A page whose command is gone is
deleted. Commit the pages: the test suite fails and names a page that differs from the specs.]],
    group = "Check your work",
    patch = { job = "docs", file = "docs.patch" },
    run = function(_: unknown, _: unknown, ctx: command.Ctx): number
        local pages = help.markdown_pages(registry.load(ctx.root))
        local changed = help.sync_pages(ctx.root, pages, true)
        command.say(`Brought {#changed} of {#pages} pages in generated/commands up to date.`)
        return 0
    end,
})
