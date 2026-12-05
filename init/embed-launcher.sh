#!/bin/sh
# Runs the dev release that ../VERSION pins, fetching it on first use.
set -eu
caller_umask=$(umask)
umask 077

CONNECT_SECONDS=15
MAX_SECONDS=600

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

here=$(cd "$(dirname "$0")" && pwd -P)
pin="$here/../VERSION"
[ -f "$pin" ] || fail "The pin file $pin is missing."
tag=$(tr -d ' \t\r\n' <"$pin")
case "$tag" in
v[0-9]*.[0-9]*.[0-9]* | [0-9]*.[0-9]*.[0-9]*) ;;
*) fail "The pin file $pin does not hold a release tag." ;;
esac
case "$tag" in
*[!A-Za-z0-9.+-]*) fail "The pin file $pin does not hold a release tag." ;;
esac

system=$(uname -s)
machine=$(uname -m)
case "$system/$machine" in
Linux/x86_64) triple=x86_64-unknown-linux-musl ;;
Darwin/x86_64) triple=x86_64-apple-darwin ;;
Darwin/arm64 | Darwin/aarch64) triple=aarch64-apple-darwin ;;
FreeBSD/amd64 | FreeBSD/x86_64) triple=x86_64-unknown-freebsd ;;
*) fail "The release holds no binary for $system on $machine." ;;
esac
asset="dev-$tag-$triple"

case "${XDG_CACHE_HOME:-}" in
/*) cache=$XDG_CACHE_HOME ;;
*) cache=${HOME:-}/.cache ;;
esac
[ "$cache" != "/.cache" ] || fail "Home is not set, so there is no cache folder."
root="$cache/dev/embed"
dir="$root/$tag"
bin="$dir/dev"
uid=$(id -u)

# A path is ours when this user owns it and neither the group nor others can write it
ours() {
    [ -n "$(find "$1" -prune -user "$uid" ! -perm -020 ! -perm -002 2>/dev/null)" ]
}

# Refuse a cache that another user owns, others can write or a link stands in for
guard() {
    if [ -L "$1" ]; then
        fail "The cache path $1 is a symbolic link."
    fi
    if [ -e "$1" ] && ! ours "$1"; then
        fail "The cache path $1 is owned by someone else or others can write to it."
    fi
}

# Take write off dev's own cache folder, which a loose umask opens and which holds nothing we run
if [ -d "$cache/dev" ] && [ ! -L "$cache/dev" ] && [ -n "$(find "$cache/dev" -prune -user "$uid" 2>/dev/null)" ]; then
    chmod go-w "$cache/dev"
fi

guard "$cache/dev"
guard "$root"
guard "$dir"
guard "$bin"

if [ ! -f "$bin" ] || [ ! -x "$bin" ]; then
    command -v curl >/dev/null 2>&1 || fail "Curl is required to fetch dev $tag."
    mkdir -p "$root"
    chmod 700 "$root" 2>/dev/null || true
    guard "$root"

    tmp=$(mktemp -d "$root/.fetch.XXXXXX") || fail "Could not make a folder in $root."
    trap 'rm -rf "$tmp"' EXIT HUP INT TERM
    chmod 700 "$tmp"

    if [ -n "${DEV_RELEASE_URL:-}" ]; then
        base=$DEV_RELEASE_URL
        fetch() { curl -fsSL --connect-timeout "$CONNECT_SECONDS" --max-time "$MAX_SECONDS" -o "$2" "$1"; }
    else
        base="https://github.com/chipsenkbeil/dev/releases/download/$tag"
        fetch() {
            curl -fsSL --proto '=https' --tlsv1.2 --connect-timeout "$CONNECT_SECONDS" \
                --max-time "$MAX_SECONDS" -o "$2" "$1"
        }
    fi

    fetch "$base/SHA256SUMS" "$tmp/SHA256SUMS" || fail "Could not download $base/SHA256SUMS."
    fetch "$base/$asset" "$tmp/$asset" || fail "Could not download $base/$asset."

    want=$(awk -v name="$asset" '$2 == name || $2 == "*" name { print tolower($1); exit }' "$tmp/SHA256SUMS")
    [ -n "$want" ] || fail "The release has no digest for $asset in SHA256SUMS."
    case "$want" in
    *[!0-9a-f]*) fail "The digest for $asset in SHA256SUMS is malformed." ;;
    esac
    [ "${#want}" -eq 64 ] || fail "The digest for $asset in SHA256SUMS is malformed."
    if command -v sha256sum >/dev/null 2>&1; then
        got=$(sha256sum "$tmp/$asset" | awk '{ print tolower($1) }')
    elif command -v shasum >/dev/null 2>&1; then
        got=$(shasum -a 256 "$tmp/$asset" | awk '{ print tolower($1) }')
    else
        fail "Sha256sum or shasum is required to check dev $tag."
    fi
    [ "$got" = "$want" ] || fail "The asset $asset does not match SHA256SUMS: it lists $want, the download is $got."

    chmod 755 "$tmp/$asset"
    mkdir -p "$dir"
    chmod 700 "$dir"
    guard "$dir"
    mv -f "$tmp/$asset" "$bin"
    rm -rf "$tmp"
    trap - EXIT HUP INT TERM
fi

guard "$bin"
umask "$caller_umask"
exec "$bin" "$@"
