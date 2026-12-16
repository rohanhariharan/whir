# whir

A terminal multiplexer for agents. AppKit shell, **Metal** surface, tabs,
panels, a control socket, a bundled Nerd Font, and libghostty for the terminal
itself. No daemon yet.

```sh
swift run            # build and launch
swift build -c release
```

## Panels

A window is never a bare terminal. The workspace always holds at least one
panel, and a split makes two out of one — the new half opens from the seam,
which is why the gutter animates from 0 while the halves pull apart. Terminals
keep their grid until the panes stop moving, so the shell sees one resize.

A split or a new session starts in the folder you are in. A new workspace starts
at home.

A panel closes when its shell exits, wherever it is. The last one closes the
window.

| binding | action |
|---|---|
| `⌘D` | split right |
| `⇧⌘D` | split down |
| `⌘W` | close the focused panel (the last one closes the window) |
| `⌘⌥←↑→↓` | move focus |
| drag the gutter | resize a split |

## Text

| to | do |
|---|---|
| select | drag, double click for a word, triple click for a line |
| select a block | `⌥` drag |
| extend a selection | `⇧` click |
| select when a program has the mouse | hold `⇧` |
| copy, paste, select all | `⌘C`, `⌘V`, `⌘A` |
| scroll | the wheel, `⇧Page Up` and `⇧Page Down`, `⌘Home` and `⌘End` |
| find | `⌘F`, then `Return` for older and `⇧Return` for newer |
| open a link | `⌘` click |

Lines the terminal wrapped are copied as one. Files paste and drop as paths
quoted for the shell.

Text that could run by itself asks first: line breaks when the program has no
bracketed paste, or the code that ends a bracketed paste early. Links open only
if they are `http`, `https` or `mailto`; a `file` link is shown in Finder, never
opened.

History is kept up to about 32 MB per terminal.

Typing goes through the Mac's text input, so dead keys, input methods and the
emoji picker work. `⌥` types accents and symbols unless Settings → Keyboard
makes it Meta. Holding a key repeats it.

## Chrome

The title bar is one line: traffic lights, the sidebar toggle, the rail's
buttons, then the focused panel's program or folder and its path. The toggle
stays in the same spot whether the rail is open or closed.

An idle session is named after its folder and a busy one after its program.

With more than one panel, the one with the keyboard wears a hairline in the
accent colour. A terminal without the keyboard draws its cursor hollow.

Regions are told apart by surface colour: no dividers, gradients or blur. Every
colour, including the terminal's 16, is in `Theme.swift`.

## Agents

Whir supports the [Program Status Protocol](https://www.superlogical.com/rex/docs/build/program-status)
(OSC 7501), so any agent that reports its state shows up in the sidebar with
nothing to install. OpenCode does; Claude Code does from 2.1.295.

| state | sidebar |
|---|---|
| working | three dots that bounce and flash in turn |
| needs you | an amber mark and what it is asking |
| finished, failed | a green or red mark until you open the session |

A session shows its most urgent pane, and a folded workspace its most urgent
session. With the sidebar closed, its button turns amber when an agent is
waiting. An agent that goes from working straight to idle counts as finished.

Needs you, finished and failed each have a sound, set in Settings (`⌘,`). The
pane you are typing in stays silent.

## CLI

The app listens on `~/Library/Application Support/whir/control.sock`, and the
same binary speaks to it. No separate client to install.

```sh
whir split right        # or: whir split, whir panel
whir split down
whir close
whir focus left|right|up|down
whir settings
whir shot /tmp/x.png    # dev: capture the window without quitting
```

Point `whir` at the built binary for now: `./.build/debug/whir split right`.

## Dev hooks

| variable | effect |
|---|---|
| `WHIR_APPEARANCE=light` | force a light appearance |
| `WHIR_RUN="ls -la"` | type a command into the shell 0.7s after launch |
| `WHIR_SHOT=/tmp/x.png` | screenshot the window after 2s and quit |
| `WHIR_DEBUG=1` | stroke the cell rects so layout can be checked |

## Rendering

`MetalSurface` draws the whole grid as one instanced-quad pass: a glyph atlas
rasterised with Core Text at backing scale, one texture, one pipeline, one draw
call per frame. Backgrounds, underlines and the cursor are the same quad with a
white texel, so there is a single shader. Redraws are coalesced to one per run
loop turn.

`whir metalshot /tmp/x.png` renders the surface offscreen and writes a PNG —
the window server will not hand back our own Metal content without
screen-recording permission.

## Type

FiraCode Nerd Font Mono ships in `Sources/whir/Resources` and is registered at
launch, so powerline arrows, git glyphs and folder icons render instead of
boxes. Anything it lacks, such as the symbols agent CLIs use, comes from a
system font. Box lines and powerline arrows are stretched to fill their cell so
they always join up.

## libghostty-vt

The terminal **is** libghostty-vt. `Scripts/build-libghostty.sh` clones Ghostty
and builds it as an xcframework (needs zig >= 0.17.0 and Xcode); SwiftPM takes
it as a binary target.

- **Parsing and state**: `ghostty_terminal_*`. No hand-written VT is left in
  the tree.
- **Drawing**: `ghostty_render_state_*` — per cell a codepoint, resolved
  foreground and background colour and attribute flags, straight into
  `MetalSurface`'s instance buffer. Scroll regions, alternate screen, wide
  characters and every SGR form come with it.
- **Input**: `ghostty_key_encoder_encode`, synced with
  `ghostty_key_encoder_set_from_terminal` so DECCKM, the kitty keyboard
  protocol and modifier handling are the library's problem, not ours.
- **Replies**: `GHOSTTY_TERMINAL_OPT_WRITE_PTY` hands device status reports,
  device attributes and mode queries back to the pty. `printf '\033[6n'`
  now answers `CSI 3;1 R` instead of silence.

- **Selection, search and paste**: `ghostty_selection_gesture_*`,
  `ghostty_search_*` and `ghostty_terminal_paste`. Whir supplies events, colours
  and the question before a risky paste.

## Shape

```
AppDelegate            window, menu, control socket
  TabHost              workspaces, sessions, the sidebar
    Session            the split tree; always >= 1 panel
      SplitNodeView    two children + a draggable gutter, ratio-driven
        PanelView      rounded surface, one terminal, the find bar
          TerminalView     keyboard, pointer, links, clipboard
            GhosttyVT        libghostty-vt
            MetalSurface     draws the grid
            TerminalSession  forkpty, read and write, winsize
```

Ratios, not frames: resizing a window is a re-layout, dragging a gutter is one
number, and the tree is already the shape the daemon will ship over the wire.

## Not yet

- programs reading or writing the clipboard (OSC 52)
- kitty graphics, ligatures
- `whird`: the daemon, so a session outlives the window
