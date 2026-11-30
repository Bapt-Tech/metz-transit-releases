# Le Met' Live - Downloads

Download builds of **Le Met' Live** (live buses, departures and trip planning for the Le Met' network in Metz).
This repository contains **releases only**, no source code.

## Download

Go to **[Releases](../../releases)**. The newest stable version is marked *Latest*.

| File | For |
| --- | --- |
| `LeMetLive.exe` | Windows (portable, x64) |
| `LeMetLive-linux-x64` | Linux (portable, x64) |
| `LeMetLive.apk` | Android |

Pre-releases named **DEV BUILD** are unstable test builds; only the most recent few are kept.

## How this repository works

`scripts/mirror-releases.sh` copies published releases (notes and files) from the private source repository.
It runs hourly and can also be triggered right after a release is published. Nothing else is copied.
Only the three client downloads above are copied (their `-DEV` names for dev builds). Any other file is skipped,
and removed from earlier copies. Change the list with the `INCLUDE_ASSETS` regular expression
(default `^LeMetLive(-DEV)?(-linux-x64|\.apk|\.exe)$`).

### Setup

1. Repository variable `SRC_REPO` = `owner/source-repo`. Optional `KEEP_DEV` = number of dev builds to keep (default 3).
2. Repository secret `SRC_TOKEN` = fine-grained personal access token with read-only **Contents** access to the source repo.

### Instant updates (optional)

Add a final step to the source repo's release workflows, with a secret `RELEASES_REPO_TOKEN` (fine-grained token with
**Contents: read and write** on this repository):

```yaml
- name: Notify releases repo
  run: gh api repos/OWNER/RELEASES_REPO/dispatches -f event_type=release-published
  env:
    GH_TOKEN: ${{ secrets.RELEASES_REPO_TOKEN }}
```
