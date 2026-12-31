-- Run each job on the Arch Linux target
local CARGO = "export PATH=$HOME/.cargo/bin:$PATH; "
local PINNED = '"$(cat .dev/rust-nightly)"'
local NIGHTLY_RUSTFMT = "cargo +"
    .. PINNED
    .. " fmt --version || rustup toolchain install "
    .. PINNED
    .. " --profile minimal -c rustfmt"
local STYLUA_URL = "https://github.com/JohnnyMorganz/StyLua/releases/download/v$version/"
    .. "stylua-linux-x86_64.zip"
local STYLUA_INSTALL = CARGO
    .. "stylua --version; "
    .. "read -r version sha < .dev/stylua-version; "
    .. 'stylua --version | grep -qx "stylua $version" || { '
    .. 'tmp=$(mktemp -d) && curl -fsSL -o "$tmp/stylua.zip" '
    .. STYLUA_URL
    .. ' && echo "$sha  $tmp/stylua.zip" | sha256sum -c - '
    .. '&& mkdir -p "$HOME/.cargo/bin" '
    .. '&& unzip -o -q "$tmp/stylua.zip" -d "$HOME/.cargo/bin" '
    .. '&& chmod +x "$HOME/.cargo/bin/stylua"; }'
local PACMAN_PACKAGES =
    "git jujutsu bats shellcheck shfmt stylua selene luau ast-grep jq go-yq dash stow ripgrep fd sd man-db zsh fish unzip"
local ROOT_CLONE = "/root/dev"

local function real_root(file, name)
    local run = "sudo bash -c 'cd "
        .. ROOT_CLONE
        .. " && bash "
        .. file
        .. " </dev/null' >$log 2>&1"
    local check = "if grep -q '^SKIP real-root' $log; then echo 'a real-root case skipped in "
        .. file
        .. "'; exit 1; fi"
    ci.sh(
        "log=$(mktemp); "
            .. run
            .. "; status=$?; cat $log; [ $status -eq 0 ] || exit $status; "
            .. check,
        { title = name }
    )
end

local function shell_quote(word)
    return "'" .. (word:gsub("'", "'\\''")) .. "'"
end

local function selects(file)
    if #ci.args == 0 then
        return true
    end
    for _, arg in ipairs(ci.args) do
        local path = arg:gsub("^%./", ""):gsub("/+$", "")
        if file == path or file:sub(1, #path + 1) == path .. "/" then
            return true
        end
    end
    return false
end

local function prepare()
    ci.sh(
        "command -v pacman >/dev/null || { echo 'This pipeline installs its tools with pacman. Set default_target to an Arch Linux target.'; exit 1; }",
        { title = "check pacman" }
    )
    ci.sh(
        "missing=$(pacman -T "
            .. PACMAN_PACKAGES
            .. ") || sudo pacman -Syu --noconfirm --needed $missing",
        { title = "install packages" }
    )
end

return {
    name = "jobs",
    on = { change = true },
    jobs = {
        lock = {
            title = "Update Cargo.lock for a changed manifest on ${target}",
            run = function()
                prepare()
                local resolve = "cargo fetch"
                if #ci.args > 0 then
                    resolve = "cargo update"
                    for _, word in ipairs(ci.args) do
                        resolve = resolve .. " " .. shell_quote(word)
                    end
                end
                ci.sh(
                    "git init -q && git add -A"
                        .. " && git -c user.name=ci -c user.email=ci@localhost"
                        .. " commit -q --allow-empty -m tree"
                        .. " && "
                        .. CARGO
                        .. resolve
                        .. " && git diff > lock.patch",
                    { title = "Resolve the new dependencies" }
                )
                ci.artifact(ci.capture("pwd") .. "/lock.patch")
            end,
        },
        rustfmt = {
            title = "Format the crate on ${target}",
            run = function()
                ci.sh(
                    CARGO .. "rustup toolchain list; " .. NIGHTLY_RUSTFMT,
                    { title = "Find a nightly rustfmt" }
                )
                ci.sh(
                    CARGO
                        .. "cargo +"
                        .. PINNED
                        .. " fmt && tar czf formatted.tgz build.rs src tests/*.rs",
                    { title = "Format the Rust" }
                )
                ci.artifact("formatted.tgz")
            end,
        },
        docs = {
            title = "Run dev docs on ${target}",
            run = function()
                prepare()
                ci.sh(CARGO .. "cargo build --locked", { title = "build" })
                ci.sh(
                    "git init -q && git add -A"
                        .. " && git -c user.name=ci -c user.email=ci@localhost"
                        .. " commit -q --allow-empty -m tree"
                        .. " && "
                        .. CARGO
                        .. "./target/debug/dev docs </dev/null && git add -A"
                        .. " && git diff --cached > docs.patch",
                    { title = "docs" }
                )
                ci.artifact(ci.capture("pwd") .. "/docs.patch")
            end,
        },
        stylua = {
            title = "Format the Luau on ${target}",
            run = function()
                ci.sh(
                    "command -v stylua || sudo pacman -S --noconfirm --needed stylua",
                    { title = "Find stylua" }
                )
                ci.sh(
                    "stylua luau tests && tar czf stylua.tgz luau tests",
                    { title = "Format the Luau" }
                )
                ci.artifact("stylua.tgz")
            end,
        },
        snapshots = {
            title = "Rewrite the help snapshots on ${target}",
            run = function()
                ci.sh(CARGO .. "cargo build --locked", { title = "Build" })
                ci.sh(
                    "UPDATE_SNAPSHOTS=1 bash tests/dev/help_test.sh </dev/null >snapshots.log; rc=$?; cat snapshots.log; "
                        .. "[ $rc -le 1 ] && tail -n 1 snapshots.log | grep -q ' failed$'",
                    { title = "Rewrite the snapshots" }
                )
                ci.sh(
                    "tar czf snapshots.tgz tests/dev/fixtures/help-snapshots",
                    { title = "Pack the snapshots" }
                )
                ci.artifact("snapshots.tgz")
            end,
        },
        bench = {
            title = "Measure the interrupt hook on ${target}",
            matrix = { { target = "linux-rust" } },
            run = function()
                ci.sh(
                    CARGO .. "cargo bench --locked --bench interrupt_hook",
                    { title = "Run the benchmark" }
                )
            end,
        },
        targets = {
            title = "Build the release binary on ${target}",
            run = function()
                local triple = "x86_64-unknown-linux-musl"
                ci.sh(
                    CARGO .. "rustup target add " .. triple,
                    { title = "Add the " .. triple .. " target" }
                )
                ci.sh(
                    CARGO .. "cargo zigbuild --locked --release --target " .. triple,
                    { title = "Build for " .. triple }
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
                    { title = "Run the native suite on the release binary" }
                )
                ci.sh([[sudo unshare -m sh -c '
set -e
for dir in /etc/ssl /etc/ca-certificates /etc/pki; do
    if [ -d "$dir" ]; then mount -t tmpfs tmpfs "$dir"; fi
done
unset SSL_CERT_FILE SSL_CERT_DIR CURL_CA_BUNDLE
rc=0
curl -sS -o /dev/null --max-time 30 https://github.com || rc=$?
echo "control: curl exited $rc under the mask"
if [ "$rc" -ne 60 ] && [ "$rc" -ne 77 ]; then
    echo "The CA bundle is still visible to curl, or the network failed."
    exit 1
fi
"$0" -l tests/native/fixtures/https_get.luau
' ]] .. binary, { title = "Fetch an HTTPS host with no CA bundle visible" })
                ci.artifact(binary)
            end,
        },
        build = {
            title = "Format, lint and test the crate on ${target}",
            run = function()
                ci.sh(CARGO .. NIGHTLY_RUSTFMT, { title = "Find a nightly rustfmt" })
                ci.sh(
                    CARGO .. "cargo +" .. PINNED .. " fmt --check",
                    { title = "Check the formatting" }
                )
                ci.sh(
                    "command -v stylua || sudo pacman -S --noconfirm --needed stylua",
                    { title = "Find stylua" }
                )
                ci.sh("stylua --check luau tests", { title = "Check the Luau formatting" })
                ci.sh(CARGO .. "cargo build --locked", { title = "Build" })
                ci.sh(
                    CARGO .. "cargo clippy --locked --all-targets -- -D warnings",
                    { title = "Run clippy" }
                )
                ci.sh(CARGO .. "cargo test --locked", { title = "Run the Rust tests" })
                ci.sh(
                    "mv luau luau.away && ./target/debug/dev -l tests/native/runtime_test.luau; status=$?; mv luau.away luau; exit $status",
                    { title = "Run the native suite with no luau folder" }
                )
                local triple = "x86_64-unknown-linux-musl"
                ci.sh(
                    CARGO
                        .. "rustup target add "
                        .. triple
                        .. " && cargo zigbuild --locked --target "
                        .. triple,
                    { title = "Build the static binary" }
                )
                local binary = "target/" .. triple .. "/debug/dev"
                ci.sh(
                    "file " .. binary .. " && " .. binary .. " -l tests/native/runtime_test.luau",
                    { title = "Run the static binary in the container" }
                )
                ci.artifact("Cargo.lock")
            end,
        },
        lint = {
            title = "lint on ${target}",
            reuse = true,
            run = function()
                prepare()
                ci.sh(STYLUA_INSTALL, { title = "Install the pinned stylua" })
                ci.sh(CARGO .. "cargo build --locked", { title = "build" })
                local command = "./target/debug/dev lint"
                for _, word in ipairs(ci.args) do
                    command = command .. " " .. shell_quote(word)
                end
                ci.sh(CARGO .. command .. " </dev/null", { title = "lint" })
            end,
        },
        test = {
            title = "test on ${target}",
            reuse = true,
            run = function()
                prepare()
                ci.sh(CARGO .. "cargo build --locked --bins --examples", { title = "build" })
                ci.sh(CARGO .. "./target/debug/dev test </dev/null", { title = "test" })
                local root_files = {}
                for _, entry in ipairs({
                    { file = "tests/dev/root_test.sh", name = "root test" },
                    { file = "tests/dev/tools_test.sh", name = "tools test" },
                }) do
                    if selects(entry.file) then
                        root_files[#root_files + 1] = entry
                    end
                end
                if #root_files == 0 then
                    return
                end
                ci.group("Real root", function()
                    ci.sh(
                        "sudo rm -rf " .. ROOT_CLONE .. ' && sudo cp -a "$PWD" ' .. ROOT_CLONE,
                        { title = "copy clone" }
                    )
                    ci.sh(
                        "sudo chown -R root:root "
                            .. ROOT_CLONE
                            .. " && sudo chmod -R go-w "
                            .. ROOT_CLONE,
                        { title = "chown clone" }
                    )
                    for _, entry in ipairs(root_files) do
                        real_root(entry.file, entry.name)
                    end
                end)
            end,
        },
    },
}
