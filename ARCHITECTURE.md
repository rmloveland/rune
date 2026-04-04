# ARCHITECTURE

updated: 2025-02-10

This repository contains **rune** ("RUNE is Undeniably Not Emacs"), a tiny
vi-ish terminal editor implemented as a single Perl script: `rune.pl`.

The code is intentionally split into two logical packages inside that file:

- `Rune::Core`: unit-testable editing engine and state machine (pure-ish logic).
- `RUNE`: terminal UI (raw-mode terminal control, key decoding, rendering, prompts,
  file I/O) and the main event loop.

Tests in `t/core.t` primarily exercise `Rune::Core` directly, with a small
amount of coverage for `RUNE::handle_normal` command wiring.

---

## Repository layout

- `rune.pl` — the full editor implementation (core + UI + embedded POD).
- `t/core.t` — test suite; `require "./rune.pl"` and calls into `Rune::Core`
  (and a few `RUNE::*` functions).
- `README.pod` — generated from the POD at the bottom of `rune.pl`.
- `Makefile` — developer workflow (test, tidy, generate README, install).
- `AGENTS.md` — contributor/agent notes and invariants.

---

## High-level data flow

1. **Startup** (`RUNE::main`)
   - `load_file($filename)` reads the file into an array of lines (no trailing
     `\n` in stored lines).
   - `Rune::Core::mk_state(lines => ..., filename => ...)` creates the editor
     state hashref `$E`.
   - Terminal is switched into raw mode (`term_enter_raw`).

2. **Event loop** (`RUNE::event_loop`)
   - Update terminal size (`term_update_size`).
   - Repeatedly:
     - Clear expiring status message (`maybe_clear_status`).
     - Full redraw of the screen (`render`).
     - Read one logical key (`read_key`) and dispatch it (`dispatch_key`).
     - Clamp cursor and scroll offsets (`Rune::Core::clamp_cursor`,
       `Rune::Core::ensure_cursor_visible`).

3. **Shutdown**
   - `try_quit` sets `$E->{quit}` (with a dirty-check unless forced).
   - Terminal is restored (`term_leave_raw`).

---

## Core: `Rune::Core`

### State model (`$E`)

The editor state is a Perl hashref conventionally named `$E`. Important fields:

- **Buffer**
  - `lines`: arrayref of strings; invariant: always at least one line (`['']`).
- **Cursor / viewport**
  - `cy`, `cx`: 0-based cursor line/column.
    - `cx` is allowed to equal `length(line)` (cursor at EOL insertion point).
  - `top`: vertical scroll offset (line index of top screen row).
  - `left`: horizontal scroll offset (character offset; not tab-expanded).
  - `want_x`: preferred column for vertical movements.
- **Mode / command parsing**
  - `mode`: `'NORMAL'` or `'INSERT'`.
  - `pending`: operator-pending key for multi-key commands (`d`, `y`, `g`, `r`).
- **Dirty / status**
  - `dirty`: buffer modified flag (used for quit guard and status line).
  - `status_msg`, `status_until`: status display is managed by UI but stored here.
- **Undo**
  - `undo_stack`: list of snapshots.
  - `undo_max`: cap on stack size (default ~200).
  - `insert_burst`: coalescing flag for insert sessions.
- **Search**
  - `last_search`, `has_search`, `last_search_dir`.
- **Marks / jumps**
  - `jumpstack`: stack of prior positions (cy/cx/top/left/want_x).
  - `last_jump`: last pushed position (used as region anchor).
- **Region selection (charwise)**
  - `region_active`, `region_anchor`, `region_point`.

### Invariants

After any operation that may change buffer or cursor position, the UI loop calls:

- `clamp_cursor($E)` — keeps `cy` and `cx` within valid ranges; keeps `top/left`
  non-negative.
- `ensure_cursor_visible($E)` — adjusts `top` and `left` to keep cursor within
  the visible viewport given `$E->{rows}`/`$E->{cols}`.

Tests in `t/core.t` enforce the most important invariants:

- `@{$E->{lines}} >= 1`
- `0 <= cy <= $#lines`
- `0 <= cx <= length(lines[cy])`

### Undo design

Undo is snapshot-based:

- `undo_take($E)` pushes a snapshot of `lines`, cursor, viewport, `want_x`, and
  `dirty`, and clears any redo history.
- `undo_save($E)` is the public entrypoint:
  - In `INSERT` mode, snapshots are **coalesced** using `insert_burst` so that a
    whole insert session becomes one undo step.
  - In `NORMAL` mode, it takes a snapshot on every call.

`undo_restore($E)` pops one snapshot, restores fields, and returns to `NORMAL`
mode (also clears `pending` and `insert_burst`).

`redo_restore($E)` reapplies the most recently undone snapshot. Any fresh edit
clears the redo stack.

**Guideline:** call `undo_save($E)` *before* mutating operations.

### Editing primitives

Core provides small, composable operations:

- Insert: `enter_insert`, `leave_insert`, `insert_char`, `insert_newline`.
- Delete: `backspace`, `delete_char_under`, `delete_line`.
- Word ops: `move_word_fwd/back`, `delete_word_fwd/back`.
- Line ops: `open_line_above/below`, `join_line`.
- Yank/paste:
  - Linewise: `yank_line`, `paste_lines_below` (linewise).
  - Charwise region: `yank_region` stores `yank_kind='char'` and `yank_text`;
    paste inserts at cursor via `_insert_text_at_cursor`.
- Search: `search_from` (literal `index`), `search_next` (wraparound).
- Bracket matching: `match_bracket` (naive nesting; doesn’t parse strings/comments).
- Jumps: `push_jump`, `jump_back`.

### Region selection, shell, and replace

Region is a charwise span between two positions:

- `region_bounds` normalizes anchor/point so (start <= end).
- `yank_region`/`delete_region` operate across lines and preserve newline
  semantics (region extraction adds `\n` between lines).
- `shell_on_region($E, $cmd)`:
  - Extracts region text, runs `$cmd` via `IPC::Open3` as a single string, feeds
    text to stdin, captures stdout/stderr.
  - Replaces the region with stdout; if the command exits non-zero, replaces with
    stderr.
- `replace_in_region($E, $search, $replace)` does literal search/replace within
  region bounds. It uses `undo_take` per match (intentionally granular).

### Clipboard integration (best-effort)

When yanking/deleting, core calls `_clipboard_copy($text)` which attempts to pipe
text to an external clipboard helper:

- macOS: `pbcopy`
- Windows: `cmd /c clip`
- Wayland: `wl-copy`
- X11: `xclip` or `xsel`

Failures are ignored by design (should not crash the editor).

---

## UI: `RUNE`

### Terminal control

- Uses `Term::ReadKey` to enter raw mode and read keystrokes.
- Raw mode setup (`term_enter_raw`) disables autowrap and clears the screen.
- Restore (`term_leave_raw`) resets attributes, clears screen, restores cooked mode.
- `term_update_size` uses `GetTerminalSize` and stores `rows`/`cols` in `$E`.

### Rendering model

Rendering is a **full redraw** each loop iteration:

- Cursor is placed using ANSI cursor positioning.
- Text area is `rows - 1` lines; the last row is the status line.
- Empty rows past EOF display `~`.
- Horizontal scrolling:
  - If `$E->{left} > 0`, display uses `substr($line, $left, $safe_cols)`.
  - If `left == 0`, tabs are expanded for display only (tabstop 8).
  - This implies tab-expanded horizontal scrolling is not implemented.

Cursor column computation:

- If `left > 0`, cursor column is `cx - left`.
- Else, cursor column uses `_viscol_upto` (tab-expanded visual column).

### Key decoding

`read_key` translates raw bytes into higher-level tokens:

- `<UP>`, `<DOWN>`, `<LEFT>`, `<RIGHT>`, `<HOME>`, `<END>`, `<PGUP>`, `<PGDN>`
- `<ESC>`, `<ENTER>`, `<TAB>`, `<BS>`
- Some control keys: `<C-S>`, `<C-R>`, `<C-Q>`, `<C-O>`, `<C-F>`, `<C-B>`, `<C-X>`, `<C-w>`
- `<M-d>` (Alt/Meta-d) via an `ESC` prefix heuristic.
- Printable characters are returned as single-character strings.

### Command dispatch and modes

- `dispatch_key` calls `handle_insert` or `handle_normal` based on `$E->{mode}`.
- `handle_normal` is a direct mapping from vi-like keys to core operations.
  - Operator-pending commands: `dd`, `yy`, `gg`, `r{char}`.
  - Movement: `hjkl`, `w`, `b`, `0`, `$`, `G`, page up/down.
  - Edit: `i/a/A/I`, `o/O`, `x`, `J`, `u`, `<C-R>`, `p`, word delete (`<M-d>`, `<C-w>`).
  - Search: `/` prompt, `n` repeat (wrap status on wrap).
  - Mark/jump: `m` pushes a jump; `<C-O>` pops from jumpstack.
  - Region selection: `<C-X><C-X>` sets region from `last_jump` to current cursor.
  - Region ops: with an active region, `y`, `d`, `!`, and `%` act on the region.
  - Save/quit: `<C-S>`, `q`, `Q`/`<C-Q>`.
- `handle_insert` inserts printable characters; supports arrows; `<ESC>` returns
  to normal; `<C-S>` saves.

### Prompts and status

- Status messages are stored in `$E` and displayed on the status line.
- `prompt($prefix)` is implemented by repeatedly rendering with a “sticky” status
  (`ttl` large), reading keys, and building a string until `<ENTER>` or `<ESC>`.

### File I/O and safety

- `load_file` reads the file into `lines` without trailing newlines.
- `save_file` writes via a same-directory temp file and `rename` into place.
- If no filename is set, `save_file` prompts for one and refuses to overwrite an
  existing path (a deliberate safety choice).
- Saving always writes a trailing newline after every line (including the last).

---

## Extending rune safely

Principles consistent with the current design:

1. **Keep buffer transformations in `Rune::Core`** so they can be unit-tested.
2. **Call `undo_save` before mutations**, and decide whether the change should be
   coalesced (insert burst) or forced-granular (`undo_take` per sub-operation).
3. **Maintain invariants**: after any operation, ensure cursor and viewport are
   clamped/visible.
4. **Prefer literal behavior**: search/replace and word motions are intentionally
   simple; avoid adding parsing complexity unless necessary.
5. **Be careful with horizontal scrolling**: rendering must tolerate `left`
   exceeding the length of short lines (use defensive `substr` logic like the
   current code).

---

## Known limitations (by design)

- No Ex command language, macros, registers, or syntax highlighting.
- Bracket matching is naive (does not ignore strings/comments).
- Horizontal scrolling is char-based; tab expansion is only used when `left == 0`.
# ARCHITECTURE

This repository contains **rune** ("RUNE is Undeniably Not Emacs"), a tiny
vi-ish terminal editor implemented as a single Perl script: `rune.pl`.

The code is intentionally split into two logical packages inside that file:

- `Rune::Core`: unit-testable editing engine and state machine (pure-ish logic).
- `RUNE`: terminal UI (raw-mode terminal control, key decoding, rendering, prompts,
  file I/O) and the main event loop.

Tests in `t/core.t` primarily exercise `Rune::Core` directly, with a small
amount of coverage for `RUNE::handle_normal` command wiring.

---

## Repository layout

- `rune.pl` — the full editor implementation (core + UI + embedded POD).
- `t/core.t` — test suite; `require "./rune.pl"` and calls into `Rune::Core`
  (and a few `RUNE::*` functions).
- `README.pod` — generated from the POD at the bottom of `rune.pl`.
- `Makefile` — developer workflow (test, tidy, generate README, install).
- `AGENTS.md` — contributor/agent notes and invariants.

---

## High-level data flow

1. **Startup** (`RUNE::main`)
   - `load_file($filename)` reads the file into an array of lines (no trailing
     `\n` in stored lines).
   - `Rune::Core::mk_state(lines => ..., filename => ...)` creates the editor
     state hashref `$E`.
   - Terminal is switched into raw mode (`term_enter_raw`).

2. **Event loop** (`RUNE::event_loop`)
   - Update terminal size (`term_update_size`).
   - Repeatedly:
     - Clear expiring status message (`maybe_clear_status`).
     - Full redraw of the screen (`render`).
     - Read one logical key (`read_key`) and dispatch it (`dispatch_key`).
     - Clamp cursor and scroll offsets (`Rune::Core::clamp_cursor`,
       `Rune::Core::ensure_cursor_visible`).

3. **Shutdown**
   - `try_quit` sets `$E->{quit}` (with a dirty-check unless forced).
   - Terminal is restored (`term_leave_raw`).

---

## Core: `Rune::Core`

### State model (`$E`)

The editor state is a Perl hashref conventionally named `$E`. Important fields:

- **Buffer**
  - `lines`: arrayref of strings; invariant: always at least one line (`['']`).
- **Cursor / viewport**
  - `cy`, `cx`: 0-based cursor line/column.
    - `cx` is allowed to equal `length(line)` (cursor at EOL insertion point).
  - `top`: vertical scroll offset (line index of top screen row).
  - `left`: horizontal scroll offset (character offset; not tab-expanded).
  - `want_x`: preferred column for vertical movements.
- **Mode / command parsing**
  - `mode`: `'NORMAL'` or `'INSERT'`.
  - `pending`: operator-pending key for multi-key commands (`d`, `y`, `g`, `r`).
- **Dirty / status**
  - `dirty`: buffer modified flag (used for quit guard and status line).
  - `status_msg`, `status_until`: status display is managed by UI but stored here.
- **Undo**
  - `undo_stack`: list of snapshots.
  - `undo_max`: cap on stack size (default ~200).
  - `insert_burst`: coalescing flag for insert sessions.
- **Search**
  - `last_search`, `has_search`, `last_search_dir`.
- **Marks / jumps**
  - `jumpstack`: stack of prior positions (cy/cx/top/left/want_x).
  - `last_jump`: last pushed position (used as region anchor).
- **Region selection (charwise)**
  - `region_active`, `region_anchor`, `region_point`.

### Invariants

After any operation that may change buffer or cursor position, the UI loop calls:

- `clamp_cursor($E)` — keeps `cy` and `cx` within valid ranges; keeps `top/left`
  non-negative.
- `ensure_cursor_visible($E)` — adjusts `top` and `left` to keep cursor within
  the visible viewport given `$E->{rows}`/`$E->{cols}`.

Tests in `t/core.t` enforce the most important invariants:

- `@{$E->{lines}} >= 1`
- `0 <= cy <= $#lines`
- `0 <= cx <= length(lines[cy])`

### Undo design

Undo is snapshot-based:

- `undo_take($E)` pushes a snapshot of `lines`, cursor, viewport, `want_x`, and
  `dirty`, and clears any redo history.
- `undo_save($E)` is the public entrypoint:
  - In `INSERT` mode, snapshots are **coalesced** using `insert_burst` so that a
    whole insert session becomes one undo step.
  - In `NORMAL` mode, it takes a snapshot on every call.

`undo_restore($E)` pops one snapshot, restores fields, and returns to `NORMAL`
mode (also clears `pending` and `insert_burst`).

`redo_restore($E)` reapplies the most recently undone snapshot. Any fresh edit
clears the redo stack.

**Guideline:** call `undo_save($E)` *before* mutating operations.

### Editing primitives

Core provides small, composable operations:

- Insert: `enter_insert`, `leave_insert`, `insert_char`, `insert_newline`.
- Delete: `backspace`, `delete_char_under`, `delete_line`.
- Word ops: `move_word_fwd/back`, `delete_word_fwd/back`.
- Line ops: `open_line_above/below`, `join_line`.
- Yank/paste:
  - Linewise: `yank_line`, `paste_lines_below` (linewise).
  - Charwise region: `yank_region` stores `yank_kind='char'` and `yank_text`;
    paste inserts at cursor via `_insert_text_at_cursor`.
- Search: `search_from` (literal `index`), `search_next` (wraparound).
- Bracket matching: `match_bracket` (naive nesting; doesn’t parse strings/comments).
- Jumps: `push_jump`, `jump_back`.

### Region selection, shell, and replace

Region is a charwise span between two positions:

- `region_bounds` normalizes anchor/point so (start <= end).
- `yank_region`/`delete_region` operate across lines and preserve newline
  semantics (region extraction adds `\n` between lines).
- `shell_on_region($E, $cmd)`:
  - Extracts region text, runs `$cmd` via `IPC::Open3` as a single string, feeds
    text to stdin, captures stdout/stderr.
  - Replaces the region with stdout; if the command exits non-zero, replaces with
    stderr.
- `replace_in_region($E, $search, $replace)` does literal search/replace within
  region bounds. It uses `undo_take` per match (intentionally granular).

### Clipboard integration (best-effort)

When yanking/deleting, core calls `_clipboard_copy($text)` which attempts to pipe
text to an external clipboard helper:

- macOS: `pbcopy`
- Windows: `cmd /c clip`
- Wayland: `wl-copy`
- X11: `xclip` or `xsel`

Failures are ignored by design (should not crash the editor).

---

## UI: `RUNE`

### Terminal control

- Uses `Term::ReadKey` to enter raw mode and read keystrokes.
- Raw mode setup (`term_enter_raw`) disables autowrap and clears the screen.
- Restore (`term_leave_raw`) resets attributes, clears screen, restores cooked mode.
- `term_update_size` uses `GetTerminalSize` and stores `rows`/`cols` in `$E`.

### Rendering model

Rendering is a **full redraw** each loop iteration:

- Cursor is placed using ANSI cursor positioning.
- Text area is `rows - 1` lines; the last row is the status line.
- Empty rows past EOF display `~`.
- Horizontal scrolling:
  - If `$E->{left} > 0`, display uses `substr($line, $left, $safe_cols)`.
  - If `left == 0`, tabs are expanded for display only (tabstop 8).
  - This implies tab-expanded horizontal scrolling is not implemented.

Cursor column computation:

- If `left > 0`, cursor column is `cx - left`.
- Else, cursor column uses `_viscol_upto` (tab-expanded visual column).

### Key decoding

`read_key` translates raw bytes into higher-level tokens:

- `<UP>`, `<DOWN>`, `<LEFT>`, `<RIGHT>`, `<HOME>`, `<END>`, `<PGUP>`, `<PGDN>`
- `<ESC>`, `<ENTER>`, `<TAB>`, `<BS>`
- Some control keys: `<C-S>`, `<C-R>`, `<C-Q>`, `<C-O>`, `<C-F>`, `<C-B>`, `<C-X>`, `<C-w>`
- `<M-d>` (Alt/Meta-d) via an `ESC` prefix heuristic.
- Printable characters are returned as single-character strings.

### Command dispatch and modes

- `dispatch_key` calls `handle_insert` or `handle_normal` based on `$E->{mode}`.
- `handle_normal` is a direct mapping from vi-like keys to core operations.
  - Operator-pending commands: `dd`, `yy`, `gg`, `r{char}`.
  - Movement: `hjkl`, `w`, `b`, `0`, `$`, `G`, page up/down.
  - Edit: `i/a/A/I`, `o/O`, `x`, `J`, `u`, `<C-R>`, `p`, word delete (`<M-d>`, `<C-w>`).
  - Search: `/` prompt, `n` repeat (wrap status on wrap).
  - Mark/jump: `m` pushes a jump; `<C-O>` pops from jumpstack.
  - Region selection: `<C-X><C-X>` sets region from `last_jump` to current cursor.
  - Region ops: with an active region, `y`, `d`, `!`, and `%` act on the region.
  - Save/quit: `<C-S>`, `q`, `Q`/`<C-Q>`.
- `handle_insert` inserts printable characters; supports arrows; `<ESC>` returns
  to normal; `<C-S>` saves.

### Prompts and status

- Status messages are stored in `$E` and displayed on the status line.
- `prompt($prefix)` is implemented by repeatedly rendering with a “sticky” status
  (`ttl` large), reading keys, and building a string until `<ENTER>` or `<ESC>`.

### File I/O and safety

- `load_file` reads the file into `lines` without trailing newlines.
- `save_file` writes via a same-directory temp file and `rename` into place.
- If no filename is set, `save_file` prompts for one and refuses to overwrite an
  existing path (a deliberate safety choice).
- Saving always writes a trailing newline after every line (including the last).

---

## Extending rune safely

Principles consistent with the current design:

1. **Keep buffer transformations in `Rune::Core`** so they can be unit-tested.
2. **Call `undo_save` before mutations**, and decide whether the change should be
   coalesced (insert burst) or forced-granular (`undo_take` per sub-operation).
3. **Maintain invariants**: after any operation, ensure cursor and viewport are
   clamped/visible.
4. **Prefer literal behavior**: search/replace and word motions are intentionally
   simple; avoid adding parsing complexity unless necessary.
5. **Be careful with horizontal scrolling**: rendering must tolerate `left`
   exceeding the length of short lines (use defensive `substr` logic like the
   current code).

---

## Known limitations (by design)

- No Ex command language, macros, registers, or syntax highlighting.
- Bracket matching is naive (does not ignore strings/comments).
- Horizontal scrolling is char-based; tab expansion is only used when `left == 0`.

<!-- eof -->
