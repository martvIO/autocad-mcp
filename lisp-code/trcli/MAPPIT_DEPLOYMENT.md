# Running the MapPit automation on another machine

Everything needed lives in this repo: the LISP library, the command catalog,
the knowledge base, and a setup script. A new PC needs AutoCAD (2014+) and
MapPit installed — at **any path** — plus this repo.

---

## Install on a new machine

```powershell
git clone <repo-url> C:\tools\autocad-mcp        # or unbundle, see below
cd C:\tools\autocad-mcp
powershell -ExecutionPolicy Bypass -File setup_trcli.ps1
```

`setup_trcli.ps1` is idempotent and supports `-WhatIf`. It:

1. **Finds MapPit** — reads AutoCAD's support search path out of the registry
   and looks for `TR_CFG.INI`; falls back to common install locations. Override
   with `-MapPitRoot D:\MapPit2025`.
2. **Writes `<MapPitRoot>\USR\acaddoc.lsp`**, generated to point at *this
   repo's* copies. That folder is first on AutoCAD's support path and already
   trusted, which is why the hook lives there rather than in the roaming
   Support folder. An existing hand-written hook is backed up first.
3. **Trusts the repo's lisp folders** (`TRUSTEDPATHS`), so loading raises no
   security prompt under `SECURELOAD`.

Then, in AutoCAD: open (or reopen) a drawing. It prints
`MapPit automation: 8/8 modules loaded.` Verify with `(tr-cli-status)` and
`(tr-cli-selftest)`.

A running AutoCAD can pick up the trusted paths without restarting — the
script prints the exact `setvar` line to paste.

### Why the library moved out of `C:\MapPit2025\CustomScripts`

It used to live inside the vendor install, where a MapPit reinstall would wipe
it and nothing was version-controlled. The repo is now the single source; the
boot hook is generated to point back at it. Update everywhere with `git pull`.

Nothing about the MapPit installation is modified except `USR\acaddoc.lsp`,
which is this project's own file.

---

## Nothing is hardcoded

| Was | Now |
|---|---|
| `C:\MapPit2025\` | `(mpc:mappit-root)` — discovered via `(findfile "TR_CFG.INI")`, then a `TRUSTEDPATHS` scan, then a last-resort default. `(tr-cli-set-mappit-root "D:\\...")` pins it. |
| `C:\temp\tr_cli_last.txt` | `%TEMP%\tr_cli_last.txt` |
| library path in the boot hook | written by `setup_trcli.ps1` from the repo's own location |

---

## Distribution without GitHub

`git bundle` packs the entire history into one file that behaves like a remote:

```powershell
# on this machine
git bundle create \\server\share\autocad-mcp-mappit.bundle --all

# on the other machine
git clone \\server\share\autocad-mcp-mappit.bundle C:\tools\autocad-mcp
cd C:\tools\autocad-mcp
powershell -ExecutionPolicy Bypass -File setup_trcli.ps1
```

To update later, re-create the bundle and `git pull` from it. Works over a
network share or a USB stick, with no accounts and no network.

### Private GitHub instead

Requires a one-time login (`gh auth login`, or an HTTPS credential):

```powershell
gh repo create <name> --private --source . --remote origin --push
# keep the upstream project reachable for future updates:
git remote add upstream https://github.com/puran-water/autocad-mcp.git
```

Local commits are on branch `mappit-points`. They are **committed**, not loose
edits, so a future `git pull` from upstream cannot silently discard them — the
failure mode that lost the window-pinning patch once before.

---

## Two AutoCAD releases on one PC

With 2014 and 2021 both running, the bridge picks whichever AutoCAD window
EnumWindows returns first — Z-order dependent, so it can silently target the
release that has no dispatcher loaded, and every call then times out.

Pin it by setting `AUTOCAD_MCP_WINDOW_MATCH=autocad 2014` in the MCP server's
environment. Without that, bring the correct AutoCAD to the foreground and run
`system init` to re-resolve the cached handle.

---

## What the MCP exposes

| Tool | Use |
|---|---|
| `trcli run/command/with_inputs/with_file` | every MapPit command, dialog-free |
| `trcli catalog` | search the ~310-command reference (offline file read) |
| `trcli kb / learn / make_point` | the knowledge base — see [MAPPIT_LEARNING.md](MAPPIT_LEARNING.md) |
| `mappit point_info/set_point_code/set_point_mark/match_point` | survey-point operations |
| `system execute_lisp` | the escape hatch; everything above is reachable through it too |

New tools appear only after the MCP server restarts (`/mcp` → reconnect). The
LISP half can be hot-reloaded through the running server:
`(load ".../lisp-code/mcp_dispatch.lsp")`.
