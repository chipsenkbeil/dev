-- Run each job on the macOS target
local CARGO = "export PATH=$HOME/.cargo/bin:$HOME/.local/bin:$PATH; "

return {
    name = "macos",
    jobs = {
        test = {
            title = "test on ${target}",
            matrix = { { target = "macos-rust", arch = "x86_64" } },
            run = function()
                if #ci.args == 0 then
                    error(
                        "Name the test paths after --, as in: ci run macos --tree local -- tests/dev/confirm.bats"
                    )
                end
                local paths = {}
                for _, path in ipairs(ci.args) do
                    table.insert(paths, "'" .. path:gsub("'", "'\\''") .. "'")
                end
                ci.sh(CARGO .. "cargo build --locked --bins --examples", { title = "build dev" })
                ci.sh(
                    CARGO .. "./target/debug/dev test " .. table.concat(paths, " ") .. " </dev/null",
                    { title = "test" }
                )
            end,
        },
    },
}
