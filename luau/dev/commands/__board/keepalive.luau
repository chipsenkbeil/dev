--!strict
local command = require("@dev/command")
local keepalive = require("@dev/board/keepalive")

---The words the command takes, which the run turns into the keepalive's args.
type Words = {
    ---the claim's state file
    state: string,
    ---the card's full id
    card: string,
    ---the fence of the claim
    fence: string,
    ---the most renewals to send
    ticks: string,
    ---the server's base URL
    url: string,
    ---the reference of the token
    reference: string,
    ---the seconds between two renewals
    tick: string,
    ---the holder's name
    name: string,
    ---the lease in seconds each renewal asks for
    lease: string,
    ---the role token file of the holder
    tokenfile: string?,
    ---the idle limit in seconds
    idle: string?,
    ---the activity stamp file of the holder's name
    seen: string?,
    ---the activity stamp file of the card
    card_seen: string?,
}

return command({
    summary = "Renew a claim on Pomb every tick while its state file holds the fence",
    hidden = true,
    remote = false,
    args = {
        { name = "state", required = true },
        { name = "card", required = true },
        { name = "fence", required = true },
        { name = "ticks", required = true },
        { name = "url", required = true },
        { name = "reference", required = true },
        { name = "tick", required = true },
        { name = "name", required = true },
        { name = "lease", required = true },
        { name = "tokenfile" },
        { name = "idle" },
        { name = "seen" },
        { name = "card_seen" },
    },
    run = function(_: command.Opts, args: Words)
        return keepalive.run({
            state = args.state,
            card = args.card,
            fence = args.fence,
            ticks = tonumber(args.ticks) or 0,
            url = args.url,
            reference = args.reference,
            tick = tonumber(args.tick) or 0,
            name = args.name,
            lease = args.lease,
            tokenfile = args.tokenfile,
            idle = tonumber(args.idle or ""),
            seen = args.seen,
            card_seen = args.card_seen,
        })
    end,
})
