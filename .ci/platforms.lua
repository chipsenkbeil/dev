-- Build and test the release binary on every platform, one job each
local CARGO = "export PATH=$HOME/.cargo/bin:$PATH; "
local PLACEHOLDER_TAG = "v0.0.0-ci"

local function tag()
    return ci.args[1] or PLACEHOLDER_TAG
end

local function keep(triple, binary)
    local folder = "dev-" .. tag() .. "-" .. triple
    if ci.target:find("^windows") then
        ci.sh({ "cmd", "/c", "mkdir", folder }, { title = "Stage the artifact" })
        ci.sh(
            { "cmd", "/c", "copy", binary:gsub("/", "\\"), folder .. "\\dev.exe" },
            { title = "Copy the binary" }
        )
    else
        ci.sh("mkdir " .. folder .. " && cp " .. binary .. " " .. folder .. "/dev", {
            title = "Stage the artifact",
        })
    end
    ci.artifact(folder)
end

local function build(triple, build_command)
    ci.sh(build_command, { title = "Build for " .. triple, env = { DEV_RELEASE_TAG = tag() } })
end

local function posix_test(binary)
    ci.sh(
        "file " .. binary .. " && " .. binary .. " release test " .. binary .. " --tag " .. tag(),
        { title = "Test the release binary" }
    )
end

local function linux()
    local triple = "x86_64-unknown-linux-musl"
    ci.sh(CARGO .. "rustup target add " .. triple, { title = "Add the " .. triple .. " target" })
    build(triple, CARGO .. "cargo zigbuild --release --locked --target " .. triple)
    local binary = "target/" .. triple .. "/release/dev"
    ci.sh("file " .. binary .. " | grep -q static", { title = "Require a static binary" })
    posix_test(binary)
    keep(triple, binary)
end

local function freebsd()
    local triple = "x86_64-unknown-freebsd"
    build(triple, CARGO .. "cargo build --release --locked --target " .. triple)
    local binary = "target/" .. triple .. "/release/dev"
    ci.sh(
        "pw useradd tester -m && chown -R tester . && su tester -c 'cd "
            .. "$PWD && ./"
            .. binary
            .. " release test "
            .. binary
            .. " --tag "
            .. tag()
            .. "'",
        { title = "Test the release binary as a user" }
    )
    keep(triple, binary)
end

local function windows()
    local triple = "x86_64-pc-windows-msvc"
    build(triple, "cargo build --release --locked --target " .. triple)
    local binary = "target/" .. triple .. "/release/dev.exe"
    local native = binary:gsub("/", "\\")
    ci.sh(
        { native, "release", "test", native, "--tag", tag() },
        { title = "Test the release binary" }
    )
    keep(triple, binary)
end

local function macos(triple, runs)
    ci.sh(CARGO .. "rustup target add " .. triple, { title = "Add the " .. triple .. " target" })
    build(triple, CARGO .. "cargo build --release --locked --target " .. triple)
    local binary = "target/" .. triple .. "/release/dev"
    if runs then
        posix_test(binary)
    else
        ci.sh("file " .. binary, { title = "Check the cross-built binary" })
    end
    keep(triple, binary)
end

return {
    name = "platforms",
    on = { trunk = true, nightly = true },
    jobs = {
        ["linux-musl"] = {
            title = "Build x86_64-unknown-linux-musl on ${target}",
            matrix = { { target = "linux-rust" } },
            run = linux,
        },
        freebsd = {
            title = "Build x86_64-unknown-freebsd on ${target}",
            matrix = { { target = "freebsd-rust" } },
            run = freebsd,
        },
        windows = {
            title = "Build x86_64-pc-windows-msvc on ${target}",
            matrix = { { target = "windows-rust" } },
            run = windows,
        },
        ["macos-intel"] = {
            title = "Build x86_64-apple-darwin on ${target}",
            matrix = { { target = "macos-rust", arch = "x86_64" } },
            run = function()
                macos("x86_64-apple-darwin", true)
            end,
        },
        ["macos-arm"] = {
            title = "Cross-build aarch64-apple-darwin on ${target}",
            matrix = { { target = "macos-rust", arch = "x86_64" } },
            run = function()
                macos("aarch64-apple-darwin", false)
            end,
        },
    },
}
