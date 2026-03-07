# AGENTS.md

Guidance for AI agents and humans working on **rune**: RUNE is Undeniably Not Emacs, a tiny vi-ish terminal editor implemented in one Perl file (`rune.pl`).

## Project overview

- **Executable:** `rune.pl` (installed as `rune` via `make install`)
- **Architecture:** single file with two logical packages:
  - `Rune::Core` – unit-testable editing engine and state machine.
  - `RUNE` – terminal UI/event loop, key decoding, rendering, prompts, file I/O.
- **Tests:** Perl tests under `t/` focus mainly on `Rune::Core` and selected `RUNE::handle_normal` behaviors.

## Common commands

### Run tests (preferred)
```sh
make test
```
Equivalent:
```sh
prove -lv t/core.t
```

### Format
```sh
make tidy
```
Uses `perltidy` on `rune.pl` and `t/*.t`.

### Lint / static checks (optional)
```sh
make critique     # perlcritic rune.pl
make podcheck     # podchecker rune.pl
```

### Regenerate docs
`README.pod` is generated from POD at the bottom of `rune.pl`:
```sh
make readme
make readme-html
```

### Install locally
Installs to `~/bin/rune` (and runs tests first):
```sh
make install
```

## Repository layout

- `rune.pl` – the editor (core + UI + embedded POD).
- `t/core.t` – test suite (expects `require "./rune.pl"`).
- `README.pod` – generated docs (`make readme`).
- `Makefile` – development workflow.

## Design invariants (important when modifying core)

The editor state is a hashref conventionally named `$E` with key fields:
- `lines` – arrayref of lines (always **at least 1** line).
- `cy`, `cx` – cursor y/x (0-based), where `cx` is allowed to equal `length(line)` (EOL).
- `top` – vertical scroll offset.
- `left` – horizontal scroll offset (char-based).
- `want_x` – preferred x when moving up/down.
- `mode` – `'NORMAL'` or `'INSERT'`.
- `dirty` – modification flag.
- Undo: `undo_stack`, `undo_max`, `insert_burst`.
- Region selection: `region_active`, `region_anchor`, `region_point`.

After operations that can move/change content, ensure:
- `Rune::Core::clamp_cursor($E)` keeps `cy/cx/top/left` in range.
- `Rune::Core::ensure_cursor_visible($E)` updates `top/left` to keep cursor onscreen.
- Tests often enforce invariants via `inv_ok()` in `t/core.t`.

## Undo model

- Call `Rune::Core::undo_save($E)` **before** mutating operations.
- Insert mode uses an **insert burst**: multiple insertions coalesce into one undo entry until leaving insert mode.
- Some operations intentionally create multiple undo entries (e.g. `%` replacement: one undo per replacement).

When adding a new editing action:
1. Decide whether it should be a single undo step or granular.
2. Add/extend tests asserting undo behavior.

## Clipboard behavior

Whenever text is yanked or deleted, rune attempts best-effort clipboard copy via an external helper:
- macOS: `pbcopy`
- Windows: `cmd /c clip`
- Wayland: `wl-copy`
- X11: `xclip` or `xsel`

This is intentionally best-effort (failures should not crash).

## Shell-on-region (`!`) behavior

- Only runs when `region_active` is true.
- Feeds region text to the command’s stdin.
- Replaces region with command stdout.
- If command exits non-zero, replaces region with stderr (still returns true from `_run_shell_cmd`, but shell_on_region returns success in current tests).
- Output may contain newlines; insertion logic must preserve trailing newline semantics.

Be careful with shell quoting: `shell_on_region($E, $cmd)` passes `$cmd` to `IPC::Open3` as a single string (shell parsing depends on platform).

## Rendering/horizontal scrolling

- Terminal runs in raw mode (`Term::ReadKey`); rendering uses ANSI escape sequences.
- Horizontal scrolling is implemented with `left` and is **char-based**.
- Rendering must avoid warnings when `left` exceeds the length of shorter visible lines (there is a regression test for this).

## Adding features safely

1. Prefer implementing logic in `Rune::Core` and test it in `t/core.t`.
2. Keep `RUNE` mostly as key decoding + calling core operations.
3. Add tests for:
   - buffer invariants (lines non-empty, cursor bounds),
   - undo/redo expectations (redo not implemented),
   - edge cases at BOF/EOF/BOL/EOL,
   - interactions with region selection.

## Known limitations (documented by tests/README)

- Bracket matching is naive: does not ignore brackets inside strings/comments.
- No Ex command language, macros, registers, visual painting, or syntax highlighting.
- No true horizontal scrolling of expanded tabs (tabs are expanded for display when `left==0`).

## Notes for agents

- Keep changes minimal and readable; this is intentionally a “small single-file editor”.
- Update `README.pod` only via `make readme` if you change embedded POD in `rune.pl`.
- When changing behavior, update or extend `t/core.t` so the intent is captured.
