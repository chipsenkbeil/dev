-- Run each job on the macOS target
local CARGO = "export PATH=$HOME/.cargo/bin:$PATH; "
local NIGHTLY_RUSTFMT =
    "cargo +nightly fmt --version || rustup toolchain install nightly --profile minimal -c rustfmt"
local BREW_FIRST = "export PATH=/opt/homebrew/bin:$PATH; "
local BREW_PACKAGES = "jj bats-core jq yq stow sd shellcheck shfmt stylua selene luau"
    .. " ast-grep cargo-nextest dash-shell ripgrep fd bash coreutils flock fish"

return {
    name = "macos",
    jobs = {
        targets = {
            name = "Build the release binary on ${target}",
            matrix = { { arch = "aarch64" } },
            run = function()
                local triple = "aarch64-apple-darwin"
                ci.sh(
                    CARGO .. "rustup target add " .. triple,
                    { name = "Add the " .. triple .. " target" }
                )
                ci.sh(
                    CARGO .. "cargo build --locked --release --target " .. triple,
                    { name = "Build for " .. triple }
                )
                local binary = "target/" .. triple .. "/release/dev"
                ci.sh(
                    "file "
                        .. binary
                        .. " && ls -l "
                        .. binary
                        .. " && "
                        .. binary
                        .. " -l tests/native/runtime_test.luau",
                    { name = "Run the native suite on the release binary" }
                )
                ci.artifact(binary)
            end,
        },
        build = {
            name = "Format, lint and test the crate on ${target}",
            matrix = { { arch = "aarch64" } },
            run = function()
                ci.sh(CARGO .. NIGHTLY_RUSTFMT, { name = "Find a nightly rustfmt" })
                ci.sh(CARGO .. "cargo +nightly fmt --check", { name = "Check the formatting" })
                ci.sh(CARGO .. "cargo build --locked", { name = "Build for aarch64-apple-darwin" })
                ci.sh(
                    CARGO .. "cargo clippy --locked --all-targets -- -D warnings",
                    { name = "Run clippy" }
                )
                ci.sh(CARGO .. "cargo test --locked", { name = "Run the Rust tests" })
            end,
        },
        test = {
            name = "test on ${target}",
            matrix = { { arch = "aarch64" } },
            run = function()
                ci.sh(
                    "HOMEBREW_NO_AUTO_UPDATE=1 brew install --quiet " .. BREW_PACKAGES,
                    { name = "install packages" }
                )
                ci.sh(CARGO .. "cargo build --locked --bins --examples", { name = "build dev" })
                ci.sh(
                    BREW_FIRST .. CARGO .. "./target/debug/dev test </dev/null",
                    { name = "test" }
                )
            end,
        },
    },
}
