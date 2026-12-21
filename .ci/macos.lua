-- Run each job on the macOS target
local CARGO = "export PATH=$HOME/.cargo/bin:$HOME/.local/bin:$PATH; "
local NIGHTLY_RUSTFMT =
    "cargo +nightly fmt --version || rustup toolchain install nightly --profile minimal -c rustfmt"

return {
    name = "macos",
    jobs = {
        build = {
            title = "Format, lint and test the crate on ${target}",
            matrix = { { arch = "aarch64" } },
            run = function()
                ci.sh(CARGO .. NIGHTLY_RUSTFMT, { title = "Find a nightly rustfmt" })
                ci.sh(CARGO .. "cargo +nightly fmt --check", { title = "Check the formatting" })
                ci.sh(CARGO .. "cargo build --locked", { title = "Build for aarch64-apple-darwin" })
                ci.sh(
                    CARGO .. "cargo clippy --locked --all-targets -- -D warnings",
                    { title = "Run clippy" }
                )
                ci.sh(CARGO .. "cargo test --locked", { title = "Run the Rust tests" })
            end,
        },
        test = {
            title = "test on ${target}",
            matrix = { { target = "macos-rust", arch = "x86_64" } },
            run = function()
                if #ci.args == 0 then
                    error(
                        "Name the test paths after --, as in: ci run macos --local -- tests/dev/confirm.bats"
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
