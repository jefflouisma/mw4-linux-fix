# Modern Warfare 4 on Fenrir

This deployment publishes the offline campaign as Fenrir app ID 14. The
76.8 GB backup remains on the `fenrir-games` PVC and is mounted recursively
read-only. A persistent OverlayFS upper layer under `/home/jeff/mw4/home`
holds only files changed by the Linux fix, texture/shader caches, the Proton
prefix, settings, and saves.

The runtime follows the Selkie publication pattern:

1. `mw4-runtime.yml` builds the release and a pinned GE-Proton runtime on
   GitHub Actions, then publishes a private `source-<commit>` GHCR tag.
2. `scripts/g913/promote-runtime.sh` resolves the immutable manifest digest,
   creates an isolated homelab worktree from `origin/main`, adds or updates
   `barleta/apps/house/fenrir/mw4-app.yaml`, and pushes that one GitOps change.
3. Argo CD reconciles the `house` application. Do not apply the App manifest
   directly as a normal deployment path.

The container starts as root only long enough to mount and later unmount the
OverlayFS view. Weston, Proton, the launcher, patcher, and game run as UID
1000 with the Fenrir input group. The source PVC is never made writable.

Before first promotion, create `/home/jeff/mw4/home` on g913 as UID/GID 1000.
The deploy workflow reuses the namespace's existing authenticated
`selkie-ghcr-pull` secret because it is a registry credential, not a
title-specific payload.

Run the automated transport/server-render smoke only when the Fenrir slot is free:

```sh
scripts/g913/playtest.sh --wait
```

The tool uses the existing paired Moonlight identity, launches app 14 at
1080p60, receives compressed video and audio packets through Moonlight Common
C, sends Start/A/stick input, captures the active server-side X11 surface
before and after input, requires `codpatch: ready`, and deletes only the exact
Session UID it created. Full frames and logs remain under ignored
`playtest-artifacts/`.

Packet arrival and server-side captures are not decoded-client gameplay
acceptance. Final validation must also open `Modern Warfare 4` in the native
Moonlight client, visibly reach campaign content, observe a specific response
to controller input, confirm audio output, and close only that test session.
