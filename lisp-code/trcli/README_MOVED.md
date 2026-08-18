# This library moved

The tr-cli MapPit automation layer used to live in
`C:\MapPit2025\CustomScripts\`. It is now maintained in the autocad-mcp repo:

    lisp-code/trcli/

Why: the vendor folder is wiped by a MapPit reinstall and nothing there was
version-controlled. The repo is now the single source, and
`setup_trcli.ps1` generates `<MapPitRoot>\USR\acaddoc.lsp` pointing back at it,
so `git pull` updates every machine.

Start with `MAPPIT_DEPLOYMENT.md`, then `MAPPIT_DRIVER_GUIDE.md`.
