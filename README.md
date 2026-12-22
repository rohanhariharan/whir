# Jet

Jet was called Whir up to version 0.8. The `whir` command still works.

A Mac terminal for working with coding agents. Run several side by side, see
which one needs you, and review what they changed without leaving the window.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/whir-dark.webp">
  <img src="docs/whir-light.webp" alt="Jet with passing tests in a terminal and, beside it, the project's files as a tree with one file's changes open.">
</picture>

- **See who needs you.** The sidebar shows which agents are working, finished or
  waiting for an answer, with a sound if you like.
- **Review their work.** Changes, files, history, branches and pull requests are
  a click away, and keep up as files change.
- **Let them help themselves.** Agents can open panes, run commands, read what
  happened and use a built-in browser, all with the `jet` command.
- **Read what they write.** Plans and notes open as formatted documents that
  follow the file.

It is native: Swift and Metal, on libghostty, in an app of about 12 MB. It is
free, and you can read its source. The [licence](LICENSE) is the Functional
Source License.

## Get it

Download it from [ptype.app](https://ptype.app/jet/#download), or build it from
source, below. It needs macOS 14 or later, on Apple silicon or Intel.

Jet isn't signed by Apple yet, so macOS blocks the download the first time. Open
it once, then choose Open Anyway in System Settings → Privacy & Security.

## Build

You need macOS 14 or later, Xcode, and zig 0.17 (`brew install zig`). The box
helper in `Box/` needs Xcode 26 or later; `Scripts/build-app.sh` builds it into
the app.

```sh
Scripts/build-libghostty.sh   # once; takes a few minutes
swift run                     # build and launch
Scripts/build-app.sh          # .build/app/Jet.app, and zips of it
Scripts/test-control.py       # after swift build: drives a copy in the background
```

`App/` holds the app's `Info.plist`, where the version number is, and what
programs running in Jet may ask macOS for. `App/Icon/draw.py` draws the icon.
After changing it, `Scripts/build-icon.sh` compiles it, which needs Xcode 26.

The app is signed for the Mac that built it. A downloaded copy is blocked until
its owner allows it in System Settings → Privacy & Security. To avoid that, set
`WHIR_SIGN_IDENTITY` to a Developer ID Application identity and have Apple
notarize the result.

`swift run` and the app keep separate settings and browser sign-ins.

## First launch

The first pane is a welcome instead of a terminal. It lists the coding agents it
knows, finds the ones on your Mac by asking your shell for its `PATH`, greys out
the rest until you install them, and sets each one up by opening it
and putting a request in its prompt: add a note about `jet guide` to the file it
reads before every conversation, such as `~/.claude/CLAUDE.md`. Jet never sends
the request. You read it and press Return. Agents that ask something first, such
as whether you trust the folder, get it once you have answered. The tick appears
when the file mentions Jet.

Then it offers to save commands to the sidebar. Right-click one there to remove
it. Help → Welcome to Jet brings the page back.

`Welcome/CodingAgent.swift` lists the agents and their files.

## Panels

A window is never a bare terminal. The workspace always holds at least one
panel, and a split makes two out of one — the new half opens from the seam,
which is why the gutter animates from 0 while the halves pull apart. Terminals
keep their grid until the panes stop moving, so the shell sees one resize.

A split or a new session starts in the folder you are in. A new workspace starts
at home.

Each panel has its icon and title on top: the title a program gives itself, or
the folder a shell is in. Point at one for its controls: split right, split
down, move to a session of its own, expand and close.

A panel closes when its shell exits, wherever it is.

| binding | action |
|---|---|
| `⌘D` | split right |
| `⇧⌘D` | split down |
| `⌘W` | close the focused panel |
| `⌘⌥←↑→↓` | move focus |
| `⇧⌘↩`, or double click the title | expand a panel over the others, or put it back |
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
| find in every terminal | `⇧⌘F`, then `Return` to go to a line |
| go to the command before, or after | `⌘↑`, `⌘↓` |
| copy what the last command printed | `⇧⌘C` |
| open a link | `⌘` click |
| clear the screen and its history | `⌥⌘K` |
| bigger, smaller, usual size | `⌘+`, `⌘-`, `⌘0`; in a browser or document they zoom the page |

Lines the terminal wrapped are copied as one. Files paste and drop as paths
quoted for the shell.

Text that could run by itself asks first: line breaks when the program has no
bracketed paste, or the code that ends a bracketed paste early. Links open only
if they are `http`, `https` or `mailto`; a `file` link is shown in Finder, never
opened.

Programs can copy to your clipboard (OSC 52), over SSH too. When one asks to read
it, Jet asks you first, and the answer lasts until that program quits. Settings →
Behavior can refuse for good.

Programs that redraw a lot can hold the screen until they are done (mode 2026), so
half a screen never shows; after a second it shows anyway. Underlines can be
double, curly, dotted or dashed, in a colour of their own.

Programs can show images with the Kitty graphics protocol, animated ones too. They
scroll with the text, show in `jet screenshot`, and are still there when you
reopen a terminal. Images have to come in the program's output: Jet won't open a
file because a program names it. Each screen keeps up to 128 MB of them.

History is kept up to about 32 MB per terminal.

In zsh each finished command has a mark at the left edge: a dot if it worked, a
red bar if it failed. The shell tells Jet what you typed, too, unless it began
with a space. Other shells don't say where a command starts, so there `⌘↑`, `⇧⌘C`
and the marks do nothing.

Typing goes through the Mac's text input, so dead keys, input methods and the
emoji picker work. `⌥` types accents and symbols unless Settings → Keyboard
makes it Meta. Holding a key repeats it.

## Chrome

The title bar is one line: traffic lights, the sidebar toggle, the rail's
buttons, then the focused panel's program or folder and its path. The toggle
stays in the same spot whether the rail is open or closed.

An idle session is named after its folder and a busy one after its program. One
with several panes shows the icons of up to three, then how many more there are;
past three, an agent with something to say comes first. Press it to list its
panes by name, and one of those to go to it. Press it again to put them away.

With more than one panel, the one with the keyboard wears a hairline in the
accent colour. A terminal without the keyboard draws its cursor hollow.

In a window the sidebar and the space around the panes are frosted glass, with
the theme's colour over it; the panes themselves are solid, so text is as clear
as ever. Full screen is solid, and so is the glass if you turn on Reduce
Transparency in System Settings. Regions are told apart by surface colour: no
dividers or gradients. Every colour, including the terminal's 16, is in
`Theme.swift`.

In full screen the empty title bar hides, and comes down with the menu bar when
you point at the top of the screen, so nothing covers the panes.

With every pane closed the window stays open on a start page: `⌘T` for a new tab,
`⇧⌘T` for what you closed, or a bookmark, which opens a tab of its own. `⌘W` there
closes the window.

`⇧⌘]` and `⇧⌘[` go to the next and previous session, and `⌘1` to `⌘9` straight to one.

`⌘K` opens the command palette: type to go to any pane, type a saved command
into this one, run anything from the menus, open a page of Settings or change
theme. Return does the top match.

File → Save Session as Layout keeps a session under a name: its panes, how they
are split, the folder each is in and what to run there. It suggests whatever is
running now. Open one from File → Layouts or the palette, and its commands run
straight away. A pane whose folder is gone opens without running anything.
Layouts are in `~/Library/Application Support/whir/layouts.json`, which only you
can read; the commands are in it as plain text.

## Agents

Jet supports the [Program Status Protocol](https://www.superlogical.com/rex/docs/build/program-status)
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

`⇧⌘A` goes to the next agent waiting for you.

While you are in another app, a notification says when an agent needs you, finishes
or fails, and when a command that ran for over 30 seconds ends (in zsh, or a shell
that marks its commands with OSC 133). Press it to go to that pane. Any program can
ask for one with OSC 9 or 777. macOS asks once whether Jet may; Settings →
Notifications turns them off.

`⇧⌘T` brings back the last pane or session you closed, up to ten of them: in
its place, in its folder, with what it showed, and with Claude Code or OpenCode
back in the conversation it had open. What was running in it stopped when it
closed, so the shell is new.

Closing a pane or session by hand with a program still running in it asks first,
naming what is running. `jet close` from an agent never asks. Settings,
Behavior, turns the question off.

Every agent in the window is listed under the button beside the branch icon, at
the foot of the sidebar, or with `⇧⌘I`: the ones asking first, then failed,
finished and working, each with what it said and for how long. Press one to go
to its pane. The button wears the most urgent mark, and the Dock icon counts the
agents asking for you. Coding agents Jet knows are listed even when they report
nothing.

Needs you, finished and failed each have a sound, set in Settings (`⌘,`). The
pane you are typing in stays silent.

## Worktrees

`⌥⌘N` starts an agent in a worktree: its own copy of the project, on its own
branch, so several can work on one project without touching each other's files.
Choose the agent and name the branch; it starts from the last commit of the branch
you are on. Copies go in `~/.whir/worktrees/<project>/<branch>`. Files git ignores,
such as `.env` and `node_modules`, aren't copied.

The list of agents shows each one's branch. In a worktree, `⌥⌘G` shows everything
done there since it left the branch it came from.

File, Finish Worktree merges it back, deletes it, or both. A merge is tried out of
sight first, so a conflict is refused with your files untouched. Deleting work that
is nowhere else asks again and says how much. The branch goes with the copy if Jet
made it; one of your own is kept.

From a pane: `jet worktree new fix-checkout -- claude`, `jet worktree`,
`jet worktree merge fix-checkout` and `jet worktree remove fix-checkout`, which
won't lose work without `--discard` or stop a program that is running there.

## Background tasks

`jet bg -- npm run dev` runs a command out of sight. It belongs to no pane, so
it outlasts the one it was started from, and can be kept when you quit.

While there are any, a button above the foot of the sidebar says how many. It
opens a list of each one, how long it has run, and how it ended. Press a task to
open it beside you. Closing that pane puts it back if it is still
running; the cross in the list stops it. The last ten to finish are kept.

What each task prints is also written to `~/Library/Logs/Whir`, in files only you
can read, even while Jet is closed. `jet log p4` says which file. They are plain
lines without colours, and go a week after their last one. Past 32 MB a log starts
again, keeping the one before it. With `--notify`, macOS tells you when a task ends.

## Commands

The app's own binary is also the command that controls it. In a pane it is on the
path as `jet`, and `$JET_PANE` is the pane's name.

```sh
jet list
jet split -- npm test           # prints the new pane's name, e.g. p2
jet bg -- npm run dev           # the same, out of sight
jet send p2 "git status" --enter
jet key p2 ctrl-c
jet read p2 --lines 200
jet read p2 --last              # only what its last command printed
jet wait p2                     # until it is done or needs an answer
jet wait --any                  # the next of your background tasks to finish
jet follow p2                   # print its output as it comes
jet events --json               # a line for everything that happens in the panes
jet browser open localhost:3000
jet browser snapshot            # the page as an outline, with refs
jet browser click e4
```

`jet help` and `jet help browser` list the rest. `--json` gives output for
programs, and `jet help json` describes it. `jet doctor` checks that everything
is installed and working. Exit codes: 0 done, 1 failed, 2 not understood, 3 ran out of time.

`jet guide` teaches an agent all of this, and `jet skill install` saves that
guide where Claude Code finds it.

`jet wait` says how a command ended, exit code included, if the shell is zsh.
Jet starts zsh with `shell.zsh`, which loads your own setup and then adds that
report and marks where each command's output starts and stops. With another shell,
logs have its prompts in them too.

Nothing a command opens takes the keyboard unless it is given `--focus`.

**Who can use it.** The socket, `~/Library/Application Support/whir/control.sock`,
is readable only by you. Any program running as you can use it, so an agent that
may run `jet` can type into your other panes and use pages you are signed in to
in Jet's browser. Settings → Agents turns commands off.

## Settings

`⌘,` opens them. Appearance picks light, dark or whatever the Mac is using, a
theme (27 of them, each in a dark and a light version), and the terminal's font, size, line spacing and ligatures. Box lines and prompt arrows are
always drawn from the bundled Fira Code, so they join up in any font. The icon
in the Dock is a white pinwheel on the gradient, or one in colour on black while
the Mac is in dark mode. If an icon style such as clear is chosen in System
Settings, on macOS 26 and later, it follows that instead. You can also keep it
light, dark or glass, which lasts until Jet quits. Keyboard lists every shortcut:
press one of Jet's own to change it, or Delete to leave it without keys. Agents
installs the guide that `jet skill install` does.

Add Theme takes a theme file from Ghostty or iTerm2. A file is one look, so it is the
dark or the light half; add "Name Dark" and "Name Light" and they become one theme.
Right-click one you added to remove it. They are kept in
`~/Library/Application Support/whir/themes`.

## Drop-down terminal

Turn it on in Settings → Keyboard, and ⌥` brings a terminal down over whatever app
you are in, full screen ones too. The same keys, or a click elsewhere, put it away,
and what runs in it carries on. Jet has to be open. Drag its lower edge to change
its height.

## Other computers

The globe at the foot of the sidebar, or ⇧⌘K, opens a terminal on another computer
over ssh. It lists the ones named in `~/.ssh/config`, and takes a `user@address` or
`user@address:port` too. Signing in happens in the pane, the way ssh always does it.
Splitting that pane opens another on the same computer, over the same connection.

If the other computer has tmux 3 or newer, shells there outlast the connection. When it
drops, the pane stays with what was on it, what was running carries on, and Return goes
back to it with everything it printed meanwhile. That holds when this Mac restarts too.
Closing the pane ends the shell over there, or the next time you connect if it can't be
reached. tmux stays out of sight: Jet uses its control mode, on a socket of its own
(`tmux -L jet`), so scrolling, search and agent status work, and your own tmux and its
settings aren't touched. Settings → Behavior turns this off. Without tmux you get a plain
shell, and Return starts a new one.

## Boxes

A box is a small Linux VM with one folder from your Mac in it, at the same path,
and nothing else from your home folder. Claude Code, OpenCode and Codex are
already in it, and you sign in to each once for all boxes. Boxes need Apple
silicon and macOS 26 or later.

```sh
jet worktree new fix-checkout --box -- claude   # a worktree, a box for it, an agent in it
jet box new                                     # a box for the folder you are in
jet split --box my-project                      # a pane on it
```

The first box downloads a Linux kernel and builds the image the others start
from. Settings → Boxes chooses the kernel, size and sign-ins, and when idle
boxes stop. `jet box help` lists the rest.

## Default terminal

Settings → Behavior makes Jet the app that opens scripts from Finder and `ssh://`
links, and gives that back to Terminal. A script from the internet asks before it
runs. An ssh link can only name a person, a computer and a port. Folders open in Jet
from Finder's Open With.

## Updates

Once a day Jet reads [ptype.app/whir.json](https://ptype.app/whir.json), which
holds the newest version number. If it is newer than yours, a round arrow shows at
the foot of the sidebar. It opens out to Update Now under the pointer, and pressing it
gets the new version and opens it around the same terminals. Nothing is downloaded
until you press that, or Update and Restart in Settings → Behavior, and it is installed only if it was signed with the key this copy knows. A copy without a key, or
one that isn't somewhere it can be replaced, opens the download page instead. The
daily request says only that it comes from Jet. Settings → Behavior shows your
version, checks at once, and can turn the daily check off. A copy run from source
has no version, so it never checks.

To release: raise the version in `App/Info.plist`, publish the zip, then put what
`swift Scripts/sign-update.swift <version> <zip>` prints in `whir.json` last. The key
is made once with `swift Scripts/sign-update.swift new-key`; what that prints goes in
`App/Info.plist` as `WhirUpdateKey`.

## Documents

`⌘O` or `jet open plan.md` shows a Markdown file in a pane, set to be read. Any
other text file opens as code, coloured and with line numbers. The pane follows
the file, so you can read a plan while an agent edits it: only what changed is
replaced, and your place is kept. `⌘[` and `⌘]` go between documents you reach by
links, and `⌘F` finds.

A document may come from anywhere, so it can't do anything. Its page has
scripting turned off and may load only pictures on this Mac; a picture on the
web becomes a link, because fetching it would tell its server you were reading.
A link to any other kind of file points it out in Finder. Markdown is parsed by
marked and coloured by highlight.js, bundled by `Scripts/build-markdown.sh`.

## Project

The branch icon at the bottom of the sidebar, `⌥⌘G` or `jet diff` opens the git
project you are in, beside the terminal:

- Changes: what isn't committed yet, what is staged, and what there is to push or
  pull. `jet diff main` shows everything since the branch left main instead.
- Files: the project as a tree, leaving out what git ignores. Click the `+2 −1`
  beside a file to see its changes there. Click its name to open it in a pane of
  its own, in Jet's viewer or in nano: Settings › Behavior has the choice.
- History: each commit, what it changed, and whether it has been pushed.
- Branches: each one and how it compares with its remote.
- Pull Requests: what is open on GitHub, with reviews, checks, comments and
  changes.

Point at a line of a diff and press the `+` to say what should be different
there. The bar at the bottom sends everything you wrote to an agent running in
the project, as one message, or copies it. Comments that aren't sent last until
you quit Jet.

It keeps up as files change, and only while it is on screen. Jet itself never
changes the project: nothing is staged, committed or undone from here.

Only Pull Requests needs an account. It uses GitHub's own `gh`, which holds the
sign-in. Authenticate runs `gh auth login` in a pane, and Jet never asks for
the token. Nothing contacts GitHub until you open that tab.

A project can carry settings that name programs for git to run, such as a diff
tool or a file monitor. Those are turned off for what Jet asks git. The pages
have scripting turned off, as documents do.

## Browser

| binding | action |
|---|---|
| `⇧⌘B` | open a browser beside this pane |
| `⌘L` | edit the address |
| `⌘R`, `⌘[`, `⌘]` | reload, back, forward |
| `⌘F` | find in the page |

It is WebKit, with sign-ins of its own. A link that opens a window opens a pane.
Right-click a link in a terminal to open it in one.

Agents read and use pages through `agent.js`, which runs where the page can't see
it. Clicks are sent by script, so a page can tell them from a person's; keys are
real. Clicks refuse what a person couldn't reach: hidden, disabled or covered.
A page's questions are answered no unless the command says `--accept`. Agents
can't choose files to upload or save downloads.

## Quitting

If something is running when you quit, Jet asks whether to keep it. Kept
terminals carry on without a window, and are back in their places, with
everything they said meanwhile, when you open Jet again. The same goes for a
crash, without the question. Settings → Behavior can answer it for good.

With nothing running, or if you choose to stop, everything ends.

Restarting your Mac stops kept terminals too, but they come back in their places
and folders, as new shells. A Claude Code or OpenCode that was running opens its
conversation again: Jet types `claude --resume <id>` or `opencode --session
<id>` at the new prompt. Every few seconds Jet notes which conversation each
agent has open, from Claude Code's note on each of its processes and OpenCode's
database. Two OpenCodes in one folder can only be told apart by time, so they
may come back in each other's panes. Background tasks don't start again, and an
agent is reopened once, not again if that fails. Settings → Behavior turns it off.

Each shell belongs to a small process of its own, a keeper, which is the same
program started as `whir __keep`. It holds the shell and a libghostty-vt copy of
the screen, answers a program's questions while no window is there to, and ends
when its shell does. There is no server to start, and one that fails takes only
its own terminal with it. Only you can connect to them.

## Dev hooks

| variable | effect |
|---|---|
| `WHIR_APPEARANCE=light` | force a light appearance |
| `WHIR_RUN="ls -la"` | type a command into the shell 0.7s after launch |
| `WHIR_SHOT=/tmp/x.png` | screenshot the window after 2s and quit |
| `WHIR_BACKGROUND=1` | start behind other windows, for tests |
| `WHIR_WELCOME=1` | with that, start with the welcome |
| `WHIR_KEEP=1` | with that, let terminals outlive the copy |
| `WHIR_SOCKET=/tmp/x.sock` | listen, speak and keep terminals somewhere else |

`jet shot x.png` captures the window, and `jet screenshot p1 x.png` one pane.

`Scripts/test-control.py` starts a copy in the background and drives it through
the commands above, terminals and browser both. `Scripts/test-keeping.py` quits
and kills one over and over, to see that terminals come back as they were.

## Rendering

`MetalSurface` draws the whole grid as one instanced-quad pass: a glyph atlas
rasterised with Core Text at backing scale, one texture, one pipeline, one draw
call per frame. Backgrounds, underlines and the cursor are the same quad with a
white texel, so there is a single shader. Redraws are coalesced to one per run
loop turn.

Screenshots render the surface offscreen: the window server will not hand back
our own Metal content without screen-recording permission.

## Type

FiraCode Nerd Font Mono ships in `Sources/whir/Resources` and is registered at
launch, so powerline arrows, git glyphs and folder icons render instead of
boxes. Anything it lacks, such as the symbols agent CLIs use, comes from a
system font. Box lines and powerline arrows are stretched to fill their cell so
they always join up.

Symbols such as `=>` and `!=` are drawn joined when the font has ligatures for
them, and come apart under the cursor. Only punctuation in one colour and style
joins, so the `+` beside an added line stays apart from the line. Each cell draws
its own slice, so a ligature can be any length (`Terminal/Ligatures.swift`).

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
  `ghostty_search_*` and `ghostty_terminal_paste`. Jet supplies events, colours
  and the question before a risky paste.

## Shape

```
AppDelegate            window, menu
  CommandRunner        answers `jet` commands
  TabHost              workspaces, sessions, the sidebar, background tasks
    Session            the split tree; always >= 1 panel
      SplitNodeView    two children + a draggable gutter, ratio-driven
        PanelView      rounded surface, the find bar
          BrowserView      a page, and what agents do to it
          TerminalView     keyboard, pointer, links, clipboard
            GhosttyVT        libghostty-vt
            MetalSurface     draws the grid
            TerminalSession  the window's end of a socket
                 Keeper        another process: the pty, the shell, its screen
```

Ratios, not frames: resizing a window is a re-layout, dragging a gutter is one
number, and `Layout` is the same tree, written down to come back to.

## Not yet

- knowing what runs on another computer, and in which folder
- reopening agents that don't say how (OSC 7577), other than Claude Code and
  OpenCode

## Licence

[FSL-1.1-MIT](LICENSE), the Functional Source License. You can read, build,
change and use Jet, at work too. You can't offer it, or something that does the
same job, to others in a commercial product. Each version becomes MIT two years
after it is released. Versions up to 0.8 were released under MIT and stay MIT.

Ghostty, Fira Code and the other parts Jet includes keep their own
licences, in `App/Licenses`.

The agent logos in `Sources/whir/Resources/agent-*.svg` belong to their owners
and are there to tell the agents apart. All but Droid's, which is from
factory.ai, are adapted from [Lobe Icons](https://github.com/lobehub/lobe-icons),
MIT, Copyright (c) 2023 LobeHub.
