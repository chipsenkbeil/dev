--!nonstrict
-- Strict typing is adopted folder by folder.
local dirs = require("@dev/dirs")
local os = require("@dev/os")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

local NAMES = {
    "HOME",
    "XDG_CONFIG_HOME",
    "XDG_DATA_HOME",
    "XDG_CACHE_HOME",
    "XDG_STATE_HOME",
    "XDG_RUNTIME_DIR",
}

-- Run `body` with the variables set as `vars` says and every other one blank
local function with_vars(vars, body)
    local previous = {}
    for _, name in NAMES do
        previous[name] = os.getenv(name)
        os.setenv(name, vars[name] or "")
    end
    local ok, err = pcall(body)
    for _, name in NAMES do
        os.setenv(name, previous[name])
    end
    assert(ok, err)
end

local windows = os.name() == "Windows"

if windows then
    check("the Windows folders are the Known Folders of the account", function()
        assert(dirs.home() ~= "")
        assert(dirs.config():find("AppData", 1, true), dirs.config())
        assert(dirs.data() == dirs.config(), dirs.data())
        assert(dirs.cache():find("AppData", 1, true), dirs.cache())
        assert(dirs.state() == dirs.cache(), dirs.state())
        assert(dirs.runtime() == nil)
    end)
else
    check("each folder defaults under HOME", function()
        with_vars({ HOME = "/home/u" }, function()
            assert(dirs.home() == "/home/u", dirs.home())
            assert(dirs.config() == "/home/u/.config", dirs.config())
            assert(dirs.data() == "/home/u/.local/share", dirs.data())
            assert(dirs.cache() == "/home/u/.cache", dirs.cache())
            assert(dirs.state() == "/home/u/.local/state", dirs.state())
            assert(dirs.runtime() == nil)
        end)
    end)

    check("an absolute XDG variable names its folder as given", function()
        with_vars({
            HOME = "/home/u",
            XDG_CONFIG_HOME = "/x/config",
            XDG_DATA_HOME = "/x/data",
            XDG_CACHE_HOME = "/x/cache",
            XDG_STATE_HOME = "/x/state",
            XDG_RUNTIME_DIR = "/x/run",
        }, function()
            assert(dirs.config() == "/x/config")
            assert(dirs.data() == "/x/data")
            assert(dirs.cache() == "/x/cache")
            assert(dirs.state() == "/x/state")
            assert(dirs.runtime() == "/x/run")
            assert(dirs.home() == "/home/u")
        end)
    end)

    check("a relative XDG variable falls back to the default", function()
        with_vars({
            HOME = "/home/u",
            XDG_CONFIG_HOME = "config",
            XDG_DATA_HOME = "data",
            XDG_CACHE_HOME = "cache",
            XDG_STATE_HOME = "state",
            XDG_RUNTIME_DIR = "run",
        }, function()
            assert(dirs.config() == "/home/u/.config", dirs.config())
            assert(dirs.data() == "/home/u/.local/share", dirs.data())
            assert(dirs.cache() == "/home/u/.cache", dirs.cache())
            assert(dirs.state() == "/home/u/.local/state", dirs.state())
            assert(dirs.runtime() == nil)
        end)
    end)

    check("an empty HOME falls back to the account's home folder", function()
        with_vars({}, function()
            local home = dirs.home()
            assert(dirs.config() == home .. "/.config", dirs.config())
            local entry, code = os.capture({ "getent", "passwd", tostring(os.getuid()) })
            if code == 0 then
                assert(home == string.match(entry, "^[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:([^:]*):"), home)
            else
                assert(string.sub(home, 1, 1) == "/", home)
            end
        end)
    end)
end

if failed then
    os.exit(1)
end
