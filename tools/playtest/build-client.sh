#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 1 || $1 != /home/jeff/mw4/home/playtest/tooling/client ]]; then
    printf 'usage: %s /home/jeff/mw4/home/playtest/tooling/client\n' "$0" >&2
    exit 2
fi
target=$1
root=/home/jeff/mw4/home/playtest/tooling/build
source_dir=$root/moonlight-common-c
build_dir=$root/moonlight-build
ssl_dir=$root/ssl
commit=b618ef257573b49d779ed8bf47ff1f46deca7154
enet=98dbb897ac4a7208038e0782cddedf89dcf0723a
nanors=a9b1636f9c98dbfdd0daeaf6982ccd24d1c30f29
ssl_sha=2b4734df0475e305ac03abb0a2cc5659651ed37ef02d967a1c4033a154cf714b
client_sha=$(sha256sum "$(dirname -- "$0")/client.c" | cut -d' ' -f1)
recipe=$(printf '%s\n' "$commit" "$enet" "$nanors" "$ssl_sha" "$client_sha" | sha256sum | cut -d' ' -f1)

mkdir -p -- "$root" "$(dirname -- "$target")"
[[ ! -L $root && $(realpath -e -- "$root") == "$root" ]]
if [[ -x $target && -f $target.version ]] && grep -qx "$recipe" "$target.version"; then
    exit 0
fi
if [[ ! -d $source_dir/.git ]]; then
    [[ ! -e $source_dir ]]
    git init -- "$source_dir"
    git -C "$source_dir" remote add origin https://github.com/moonlight-stream/moonlight-common-c.git
fi
git -C "$source_dir" fetch --depth 1 origin "$commit"
git -C "$source_dir" checkout --detach FETCH_HEAD
test "$(git -C "$source_dir" rev-parse HEAD)" = "$commit"
git -C "$source_dir" submodule update --init --recursive
test "$(git -C "$source_dir" rev-parse HEAD:enet)" = "$enet"
test "$(git -C "$source_dir/enet" rev-parse HEAD)" = "$enet"
test "$(git -C "$source_dir" rev-parse HEAD:nanors)" = "$nanors"
test "$(git -C "$source_dir/nanors" rev-parse HEAD)" = "$nanors"
git -C "$source_dir" diff --exit-code

if [[ ! -f $ssl_dir/usr/include/openssl/evp.h ]]; then
    archive=$root/libssl-dev.deb
    curl --fail --location --retry 3 \
        https://snapshot.ubuntu.com/ubuntu/20261127T180000Z/pool/main/o/openssl/libssl-dev_3.0.13-0ubuntu3.16_amd64.deb \
        --output "$archive"
    printf '%s  %s\n' "$ssl_sha" "$archive" | sha256sum --check
    mkdir -p -- "$ssl_dir"
    dpkg-deb -x "$archive" "$ssl_dir"
fi

cmake -S "$source_dir" -B "$build_dir" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
    -DCMAKE_C_FLAGS="-isystem $ssl_dir/usr/include/x86_64-linux-gnu" \
    -DOPENSSL_INCLUDE_DIR="$ssl_dir/usr/include" \
    -DOPENSSL_CRYPTO_LIBRARY=/usr/lib/x86_64-linux-gnu/libcrypto.so.3
cmake --build "$build_dir"

temporary=$(mktemp "${target}.XXXXXXXX")
trap 'rm -f -- "$temporary"' EXIT
cc -O2 -std=c11 -Wall -Wextra -Werror -I"$source_dir/src" \
    -isystem "$ssl_dir/usr/include" -isystem "$ssl_dir/usr/include/x86_64-linux-gnu" \
    "$(dirname -- "$0")/client.c" \
    "$build_dir/libmoonlight-common-c.a" "$build_dir/enet/libenet.a" \
    /usr/lib/x86_64-linux-gnu/libcrypto.so.3 -lpthread -o "$temporary"
chmod 0755 "$temporary"
mv -f -- "$temporary" "$target"
printf '%s\n' "$recipe" >"$target.version"
trap - EXIT
