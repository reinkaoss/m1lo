#!/usr/bin/env bash
# Usage: scripts/network-audit.sh <Milo.app folder, or one executable>
# Fails if any executable in the app (the app, its extensions and frameworks) imports a networking
# symbol that isn't on the allow-list below.
set -euo pipefail
TARGET="${1:?usage: network-audit.sh <Milo.app | executable>}"
[ -e "$TARGET" ] || { echo "No build at $TARGET"; exit 1; }
if [ -d "$TARGET" ]; then
  BINS=$(find "$TARGET" -type f -perm +111 -exec sh -c 'file -b "$1" | grep -q Mach-O' _ {} \; -print)
else
  BINS="$TARGET"
fi
STATUS=0
for BIN in $BINS; do

# Allow-list: exact symbol names only, each with its reason. Add nothing without a written reason.
#   _socket _connect _getaddrinfo _freeaddrinfo _bind _listen _accept _send _recv _setsockopt _shutdown:
#   MLX's distributed "ring" backend (mlx/distributed/ring/ring.cpp and mlx/distributed/utils.cpp),
#   compiled into mlx-swift unconditionally. Runs only if code calls MLX distributed init with a
#   host file; Milo never does. Decided 30/11/2026, see Docs/spikes/phase-4/README.md.
#   Runtime proof: App Privacy Report on the phone and an airplane-mode session.
ALLOWED='^_(socket|connect|getaddrinfo|freeaddrinfo|bind|listen|accept|send|recv|setsockopt|shutdown)$'

# Anything that can reach the network: Apple's networking frameworks and the BSD socket API.
NETWORK='URLSession|NSURLConnection|nw_|CFNetwork|CFSocket|CFStream|^_(socket|connect|getaddrinfo|freeaddrinfo|getnameinfo|gethostbyname.*|bind|listen|accept|send|sendto|sendmsg|recv|recvfrom|recvmsg|setsockopt|getsockopt|shutdown|inet_.*)$'
FOUND=$(nm -u "$BIN" | grep -E "$NETWORK" | sort -u || true)
UNEXPECTED=$(printf '%s\n' "$FOUND" | grep -vE "$ALLOWED" | grep . || true)
ALLOWED_SEEN=$(printf '%s\n' "$FOUND" | grep -E "$ALLOWED" | tr '\n' ' ' || true)

NAME="${BIN#$TARGET/}"
if [ -n "$UNEXPECTED" ]; then
    echo "$UNEXPECTED"
    echo "Network audit: FAILED in $NAME: unexplained networking symbols above"
    STATUS=1
elif [ -n "$ALLOWED_SEEN" ]; then
    echo "Network audit: clean: $NAME (allowed, documented: $ALLOWED_SEEN)"
else
    echo "Network audit: clean: $NAME"
fi
done
exit $STATUS
