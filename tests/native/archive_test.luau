--!nonstrict
-- Strict typing is adopted folder by folder.
local archive = require("@dev/archive")
local fs = require("@dev/fs")
local os = require("@dev/os")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    else
        print(`ok   {name}`)
    end
end

local UNIX = os.name() ~= "Windows"
local MODE_755, MODE_600 = 493, 384
local FORMATS = { "a.tar", "a.tar.gz", "a.zip" }

-- Make a folder, run `body` on it and remove it
local function with_dir(body)
    local root = assert(fs.mktemp({ prefix = "archive-test", dir = true }))
    local ok, err = pcall(body, root)
    fs.remove(root, { recursive = true })
    assert(ok, err)
end

-- Write a file below `root`, making its folders, with permission bits when `mode` is given
local function put(root, path, text, mode)
    local parent = string.match(path, "^(.*)/[^/]*$")
    if parent then
        assert(fs.mkdir(fs.join(root, parent), { parents = true }))
    end
    assert(fs.write(fs.join(root, path), text))
    if mode then
        assert(fs.chmod(fs.join(root, path), mode))
    end
end

-- Return the entry of a list that holds `path`, which a folder writes with a trailing slash
local function entry_of(entries, path)
    for _, entry in entries do
        if entry.path == path or entry.path == path .. "/" then
            return entry
        end
    end
    error(`no entry {path}`)
end

local function exists(path)
    return fs.stat(path) ~= nil
end

local function mode_of(path)
    return bit32.band(fs.stat(path).mode, 511)
end

-- Pad a header field with NUL bytes to its width
local function field(text, width)
    return text .. string.rep("\0", width - #text)
end

-- Write a number as NUL-ended octal digits filling `width` bytes
local function octal(value, width)
    return string.format("%0" .. (width - 1) .. "o", value) .. "\0"
end

-- Build a tar file of header-only entries, each `{ name, type flag, link name }`, with any name
local function tar_of(entries)
    local blocks = {}
    for _, entry in entries do
        local head = field(entry[1], 100)
            .. octal(420, 8)
            .. octal(0, 8)
            .. octal(0, 8)
            .. octal(0, 12)
            .. octal(0, 12)
            .. "        "
            .. entry[2]
            .. field(entry[3] or "", 100)
            .. "ustar\0"
            .. "00"
        head ..= string.rep("\0", 512 - #head)
        local sum = 0
        for i = 1, #head do
            sum += string.byte(head, i)
        end
        local digits = string.format("%06o", sum)
        blocks[#blocks + 1] = head:sub(1, 148) .. digits .. "\0 " .. head:sub(157)
    end
    blocks[#blocks + 1] = string.rep("\0", 1024)
    return table.concat(blocks)
end

-- Build a zip file of empty stored files with the given names, whatever they hold
local function zip_of(names)
    local locals, central, offset = {}, {}, 0
    for _, name in names do
        local head =
            string.pack("<I4I2I2I2I2I2I4I4I4I2I2", 0x04034b50, 20, 0, 0, 0, 33, 0, 0, 0, #name, 0)
        locals[#locals + 1] = head .. name
        central[#central + 1] = string.pack(
            "<I4I2I2I2I2I2I2I4I4I4I2I2I2I2I2I4I4",
            0x02014b50,
            20,
            20,
            0,
            0,
            0,
            33,
            0,
            0,
            0,
            #name,
            0,
            0,
            0,
            0,
            0,
            offset
        ) .. name
        offset += #head + #name
    end
    local directory = table.concat(central)
    local tail =
        string.pack("<I4I2I2I2I2I4I4I2", 0x06054b50, 0, 0, #names, #names, #directory, offset, 0)
    return table.concat(locals) .. directory .. tail
end

-- Extract `bytes` as the archive `name` and return what extract returns, with the folder it fills
local function extract_bytes(root, name, bytes, opts)
    assert(fs.write(fs.join(root, name), bytes))
    local out = fs.join(root, "out")
    local done, reason = archive.extract(fs.join(root, name), out, opts)
    return done, reason, out
end

-- Make a tree of a script, a private file, a text file and a link to it, and return its folder
local function sample_tree(root)
    local src = fs.join(root, "src")
    put(src, "bin/run", "#!/bin/sh\n", MODE_755)
    put(src, "secret.txt", "s", MODE_600)
    put(src, "docs/readme.md", "hi")
    if UNIX then
        assert(fs.symlink("../docs/readme.md", fs.join(src, "bin/doc")))
    end
    return src
end

-- Pack a tree in each format and unpack it again with its content, permissions and link intact
for _, name in FORMATS do
    check(`create and extract round trip a tree through {name}`, function()
        with_dir(function(root: string)
            local src = sample_tree(root)
            local file = fs.join(root, name)
            assert(archive.create(file, src))
            local out = fs.join(root, "out")
            assert(archive.extract(file, out))
            assert(fs.read(fs.join(out, "bin/run")) == "#!/bin/sh\n")
            assert(fs.read(fs.join(out, "docs/readme.md")) == "hi")
            if UNIX then
                assert(mode_of(fs.join(out, "bin/run")) == MODE_755)
                assert(mode_of(fs.join(out, "secret.txt")) == MODE_600)
                assert(fs.readlink(fs.join(out, "bin/doc")) == "../docs/readme.md")
                assert(fs.read(fs.join(out, "bin/doc")) == "hi")
            end
        end)
    end)
end

-- Pack the same tree twice and see the same bytes
for _, name in { "a.tar.gz", "a.zip" } do
    check(`create writes the same bytes for the same tree in {name}`, function()
        with_dir(function(root: string)
            local src = sample_tree(root)
            assert(archive.create(fs.join(root, "one-" .. name), src))
            assert(archive.create(fs.join(root, "two-" .. name), src))
            assert(fs.read(fs.join(root, "one-" .. name)) == fs.read(fs.join(root, "two-" .. name)))
        end)
    end)
end

-- List an archive and see each entry's kind, size, mode and link target
check("list names each entry with its kind, size, mode and target", function()
    with_dir(function(root: string)
        local src = sample_tree(root)
        for _, name in FORMATS do
            local file = fs.join(root, name)
            assert(archive.create(file, src))
            local entries = assert(archive.list(file))
            local script = entry_of(entries, "bin/run")
            assert(script.kind == "file" and script.size == 10, name)
            assert(entry_of(entries, "bin").kind == "dir", name)
            if UNIX then
                assert(script.mode == MODE_755, name)
                local link = entry_of(entries, "bin/doc")
                assert(link.kind == "link" and link.target == "../docs/readme.md", name)
            end
        end
    end)
end)

-- Drop leading folders and see the files under the rest
check("extract strips leading folders with strip_components", function()
    with_dir(function(root: string)
        local src = fs.join(root, "src")
        put(src, "pkg-1/bin/tool", "t")
        put(src, "pkg-1/README", "r")
        local file = fs.join(root, "a.tar.gz")
        assert(archive.create(file, src))
        local out = fs.join(root, "out")
        assert(archive.extract(file, out, { strip_components = 1 }))
        assert(fs.read(fs.join(out, "bin/tool")) == "t")
        assert(fs.read(fs.join(out, "README")) == "r")
        assert(not exists(fs.join(out, "pkg-1")))
    end)
end)

-- Read a download with no ending by naming its format
check("extract and list take a format for a file whose name gives none", function()
    with_dir(function(root: string)
        local file = fs.join(root, "a.tar.gz")
        assert(archive.create(file, sample_tree(root)))
        local download = fs.join(root, "download")
        assert(fs.write(download, assert(fs.read(file))))
        local entries, reason = archive.list(download)
        assert(entries == nil and string.find(reason, "must end in", 1, true), reason)
        assert(archive.list(download, { format = "tar.gz" }))
        assert(archive.extract(download, fs.join(root, "out"), { format = "tar.gz" }))
        assert(fs.read(fs.join(root, "out/docs/readme.md")) == "hi")
    end)
end)

-- Refuse an entry that climbs out with .. and see nothing written outside
check("extract refuses a tar entry with .. and names it", function()
    with_dir(function(root: string)
        local done, reason, out = extract_bytes(root, "a.tar", tar_of({ { "../evil", "0" } }))
        assert(done == nil and string.find(reason, '"../evil"', 1, true), reason)
        assert(not exists(fs.join(root, "evil")) and not exists(fs.join(out, "evil")))
    end)
end)

-- Refuse a .. in the middle of a path
check("extract refuses a .. after a folder name", function()
    with_dir(function(root: string)
        local done, reason = extract_bytes(root, "a.tar", tar_of({ { "a/../../evil", "0" } }))
        assert(done == nil and string.find(reason, '"a/../../evil"', 1, true), reason)
        assert(not exists(fs.join(root, "evil")))
    end)
end)

-- Refuse an absolute path, which would write anywhere
check("extract refuses a tar entry with an absolute path and names it", function()
    with_dir(function(root: string)
        local target = fs.join(root, "abs-target")
        local done, reason = extract_bytes(root, "a.tar", tar_of({ { target, "0" } }))
        assert(done == nil and string.find(reason, target, 1, true), reason)
        assert(not exists(target))
    end)
end)

-- Refuse the same two entries in a zip
check("extract refuses a zip entry with .. or an absolute path and names it", function()
    with_dir(function(root: string)
        local done, reason = extract_bytes(root, "a.zip", zip_of({ "../evil" }))
        assert(done == nil and string.find(reason, '"../evil"', 1, true), reason)
        done, reason = extract_bytes(root, "b.zip", zip_of({ "/evil" }))
        assert(done == nil and string.find(reason, '"/evil"', 1, true), reason)
        assert(not exists(fs.join(root, "evil")))
    end)
end)

-- Refuse .. even when strip_components would drop the folder before it
check("extract checks the whole path before it strips", function()
    with_dir(function(root: string)
        local bytes = tar_of({ { "../evil", "0" } })
        local done, reason = extract_bytes(root, "a.tar", bytes, { strip_components = 1 })
        assert(done == nil and string.find(reason, "../evil", 1, true), reason)
        assert(not exists(fs.join(root, "evil")))
    end)
end)

-- Refuse each link that leaves the folder, and a hard link to a path outside it
for _, case in {
    { "an upward link", "2", "../outside" },
    { "an absolute link", "2", "/etc/passwd" },
    { "a link with .. after a name", "2", "a/../../outside" },
    { "a hard link to a path outside", "1", "../outside" },
} do
    check(`extract refuses {case[1]} and names it`, function()
        with_dir(function(root: string)
            local bytes = tar_of({ { "l", case[2], case[3] } })
            local done, reason, out = extract_bytes(root, "a.tar", bytes)
            assert(done == nil and string.find(reason, case[3], 1, true), reason)
            assert(not exists(fs.join(out, "l")))
        end)
    end)
end

-- Refuse a device node
check("extract refuses a device entry", function()
    with_dir(function(root: string)
        local done, reason = extract_bytes(root, "a.tar", tar_of({ { "dev0", "3" } }))
        assert(done == nil and string.find(reason, '"dev0"', 1, true), reason)
    end)
end)

-- Name the endings that are not supported
check("extract and create refuse an archive whose ending is no format", function()
    with_dir(function(root: string)
        local done, reason = archive.extract(fs.join(root, "a.tar.bz2"), fs.join(root, "out"))
        assert(done == nil and string.find(reason, "a.tar.bz2", 1, true), reason)
        local made, why = archive.create(fs.join(root, "a.7z"), root)
        assert(made == nil and string.find(why, "a.7z", 1, true), why)
    end)
end)

-- Read xz but never write it
check("create refuses a .tar.xz it cannot write", function()
    with_dir(function(root: string)
        local target = fs.join(root, "a.tar.xz")
        local made, why = archive.create(target, root)
        assert(made == nil and string.find(why, "a.tar.xz", 1, true), why)
        assert(not exists(target))
    end)
end)

-- Name a file that is missing or not an archive
check("list and extract name an archive they cannot read", function()
    with_dir(function(root: string)
        local listed, reason = archive.list(fs.join(root, "missing.tar"))
        assert(listed == nil and string.find(reason, "missing.tar", 1, true), reason)
        assert(fs.write(fs.join(root, "bad.zip"), "not a zip"))
        local done, why = archive.extract(fs.join(root, "bad.zip"), fs.join(root, "out"))
        assert(done == nil and string.find(why, "bad.zip", 1, true), why)
    end)
end)

-- Keep the archive out of the folder it packs
check("create refuses an archive that would sit inside the folder it packs", function()
    with_dir(function(root: string)
        local made, reason = archive.create(fs.join(root, "a.tar"), root)
        assert(made == nil and string.find(reason, "inside the folder", 1, true), reason)
        assert(not exists(fs.join(root, "a.tar")))
    end)
end)

if failed then
    os.exit(1)
end
