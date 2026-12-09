--!strict
local command = require("@dev/command")
local os = require("@dev/os")

return command({
    summary = "Rewrite Cargo.lock on ci to meet Cargo.toml",
    long = [[
Runs `cargo fetch` without `--locked`, so cargo resolves only what Cargo.toml asks for and moves no
other crate. Run it after a dependency floor in Cargo.toml rises, to refresh Cargo.lock without a
cargo run on the laptop.

The words after `--` go to `cargo update` instead, so `dev lock -- -p serde` moves that one crate.
A cargo update that fails ends the command with cargo's error and leaves Cargo.lock as it was.]],
    group = "Check your work",
    patch = { job = "lock", file = "lock.patch" },
    passthrough = true,
    run = function(_: unknown, _: unknown, ctx: command.Ctx): number
        local argv = { "cargo", "fetch" }
        if #ctx.passthrough > 0 then
            argv = { "cargo", "update" }
            for _, word in ipairs(ctx.passthrough) do
                table.insert(argv, word)
            end
        end
        return os.run(argv, { cwd = ctx.root }) or 1
    end,
})
