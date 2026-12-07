--!strict
local command = require("@dev/command")
local os = require("@dev/os")

return command({
    summary = "Rewrite Cargo.lock on ci to meet Cargo.toml",
    long = [[
Runs `cargo fetch` without `--locked`, so cargo resolves only what Cargo.toml asks for and moves no
other crate. Run it after a dependency floor in Cargo.toml rises, to refresh Cargo.lock without a
cargo run on the laptop.]],
    group = "Check your work",
    patch = { job = "lock", file = "lock.patch" },
    run = function(_: unknown, _: unknown, ctx: command.Ctx): number
        return os.run({ "cargo", "fetch" }, { cwd = ctx.root }) or 1
    end,
})
