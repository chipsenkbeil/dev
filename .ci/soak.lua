-- Loop the signal tests beside CPU burners
local CARGO = "export PATH=$HOME/.cargo/bin:$PATH; "

local PACMAN_PACKAGES = "git jujutsu bats dash stow ripgrep fd sd man-db zsh unzip util-linux"

return {
    name = "soak",
    jobs = {
        soak = {
            title = "soak on ${target}",
            run = function()
                ci.sh(
                    "missing=$(pacman -T "
                        .. PACMAN_PACKAGES
                        .. ") || sudo pacman -Syu --noconfirm --needed $missing",
                    { title = "install packages" }
                )
                ci.sh(CARGO .. "cargo build --locked", { title = "build dev" })
                ci.sh({ "./target/debug/dev", "soak", table.unpack(ci.args) }, { title = "soak" })
            end,
        },
    },
}
