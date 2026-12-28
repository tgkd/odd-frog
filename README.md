# Odd Frog

A small native macOS launcher: global hotkey, floating panel, fuzzy search over installed
apps, your own commands, and optional window management.

## Build and run

Requires macOS 26 or later and the Xcode command line tools with Swift 6.2 or later. No Xcode project; SwiftPM plus a Makefile.

### Install a release build

```
scripts/release.sh
```

This does the whole thing in one go: release build, plugin packaging and signing, quitting the
running app, copying the bundle to `/Applications/OddFrog.app`, verifying the signature, and
relaunching. Environment variables:

| Variable | Default         | Purpose                                   |
|----------|-----------------|-------------------------------------------|
| `SIGN`   | `-` (ad-hoc)    | Code-signing identity, e.g. `OddFrog Dev` |
| `DEST`   | `/Applications` | Install directory                         |
| `LAUNCH` | `1`             | Set to `0` to install without relaunching |

```
SIGN="OddFrog Dev" scripts/release.sh
LAUNCH=0 DEST=~/Applications scripts/release.sh
```

### Develop

```
make run       # release build, bundle to build/OddFrog.app, relaunch from there
make install   # bundle and copy to ~/Applications (needed for Launch at Login)
make bundle    # build build/OddFrog.app without launching
make test      # swift test
make clean     # remove .build and build
```

`make run` launches the bundle from `build/`, so use it for quick iteration; `make install` or
`scripts/release.sh` when you want the installed copy updated.

### Develop a bundled plugin without rebuilding the app

```
make dev-plugin ID=notes          # build the core as an NDJSON provider and install it as a user plugin
make dev-plugin-remove ID=notes   # remove it; the bundled copy runs again
```

The user copy has the bundled ID, so it replaces the bundled one. Enable it once in Settings → Plugins
(its settings are separate from the bundled copy's). After each `make dev-plugin`, use Reload Plugins.
The Files plugin finds `libfff_c.dylib` this way only through `ODDFROG_FFF_LIBRARY` or a Homebrew copy
(0.12.1 or newer), because the provider is not inside the app bundle.

### File search (Files plugin)

The bundled `files` plugin (keyword `f`, off by default) searches your folders with
[fff](https://github.com/dmtrKovalenko/fff.nvim). `make bundle` fetches the pinned `libfff_c.dylib`
through `scripts/fetch-fff.sh` (checksum verified, stored in `vendor/`) and copies it into
`Contents/Frameworks`. Choose the indexed folders in Settings → Plugins → Files.

Search runs in its own process, `OddFrogFiles`, which leaves after a minute without searches. The list of
files stays on disk, so the next search starts it again in under 0.1 s. There is no folder watcher: a search
that finds an old list answers from it at once, rereads the folder in the background and then updates the
rows. With the `f` keyword a list is old after 30 seconds. In the root search a big folder may lag
behind for up to 10 minutes.

On a result ↩ opens it, ⌘↩ reveals it in Finder, ⌥⌘C copies its path, and ⌥⌘T opens its folder in the
app chosen in Settings → Plugins → Terminal.

### Emoji and symbol search (Emoji and Symbols plugins)

The bundled `emoji` (keyword `emoji`) and `symbols` (keyword `sym`) plugins search by name, by common
words (`thumbs up`, `command`, `right arrow`), and by the character itself. Return pastes the character
into the previous app, the secondary action copies it. Names come from the Unicode data in the Swift
standard library, so there is no data file to update. Emoji with skin tones and multi-person sequences
are not listed. Flags search by region code and by English and local country names.

### Dice (Dice plugin)

Type dice notation straight into the launcher, like the calculator: `d20`, `6d4+6`, `5d20+20`, `d%`.
The row shows the total and every die, Return copies the total, ⌥⌘R rolls again, the secondary action copies the whole
roll. Advantage is `2d20kh1` or `max(d20, d20)`, disadvantage is `2d20kl1` or `min(d20, d20)`.
`4d6kh3` keeps the best three of four, dropped dice are struck through. `+ - * /` and parentheses work,
division rounds down, and `к` works in place of `d` (`2к6`). One expression rolls at most 100 dice
with up to 1000 sides each.

### Calendar (Calendar plugin)

`cal` or `cal today` lists the events left today, `cal tomorrow` the events of tomorrow, `cal week` the
next seven days and `cal 12d` the next 12 days, up to 30. `cal <text>` searches titles, calendar names
and locations over the next 30 days. Return opens Calendar, Command-Return joins the meeting link when
the event has one. `cal month` opens a month window that works without Calendar access. Odd Frog asks
for Calendar access only when you activate the access row, and it does not store calendar data.

### Workflows (Workflows plugin)

A workflow is a TOML file with steps in a line: run a command, review text in the editor,
show a result. Choose the folders with workflow files in Settings → Plugins → Workflows, then type the
workflow's keyword and your text. `wf` lists the runs. Odd Frog knows no service: a workflow that
needs a model or an API calls your own command. The format, the substitution rules and the
safety notes are in [docs/workflows.md](docs/workflows.md); `docs/examples/workflows/` has a harmless
example.

### Keyboard layout

Settings › General › Input source picks a keyboard layout for the launcher, such as ABC. Odd Frog
switches to it when the launcher opens and back to the previous layout when it closes. If you switch
layouts by hand while the launcher is open, Odd Frog keeps your choice. The setting is
`[launcher] input_source = "com.apple.keylayout.ABC"` in `settings.toml`; the list shows only the
layouts enabled in System Settings › Keyboard › Text Input.

### Shortcut hints

The bottom of the launcher shows what the keys do to the selected row, such as ⌘↩ for Reveal in Finder.
Settings › General › Shortcut hints turns the bar off; the keys keep working. The setting is
`[launcher] show_hints = false` in `settings.toml`.

Hold ⌘ in the launcher to list every shortcut that works on the selected row. The list closes when you
release ⌘, and it opens even when the bar is off.

To pick an action with the arrows, press ↓ while the list is open, or press ⌘K at any time. The list then
stays without ⌘: ↑ and ↓ move through it, Return or a click runs the action, Esc goes back to the results, and typing
returns to the search. The dimmed lines at the bottom only explain other keys. A quick ⌘↑ or ⌘↓, before the list appears, still jumps to the first or last row.

Deleting takes ⌥⌘⌫ in Clipboard, Chat and Notes; a deleted note goes to the Trash. ⌥⌘P pins a clipboard
entry: it stays near the top, and neither the history limit nor Clear removes it.

### Notifications

Odd Frog posts macOS notifications under its own name: the output of `silent` scripts when they
finish, plugin messages, and failures. Turn them off in Settings › General › Notifications
(`[notifications] enabled = false` in `settings.toml`); failures still appear in the menu bar and the log.
The log (`~/Library/Logs/odd-frog.log`) records a notification by its title only, failures in full, and
the file is capped in size: the oldest lines are dropped first.

A script that keeps working after it exits, such as a download it backgrounds, can post later through
the `odd-frog://notify` URL. `body` is required, `title` defaults to "Odd Frog", both percent-encoded:

```
open -g "odd-frog://notify?title=Download%20complete&body=clip.mp4"
/usr/bin/jq -rn --arg t "$title" --arg b "$body" '"odd-frog://notify?title=\($t|@uri)&body=\($b|@uri)"'
```

### Menu bar status

A script can show a short text next to the menu bar icon with the `odd-frog://status` URL:

```
open -g "odd-frog://status?id=build&text=Tests%203/5&detail=Tests:%203%20of%205%20modules&pid=$$"
open -g "odd-frog://status?id=build"
```

| Field    | Meaning |
|----------|---------|
| `id`     | Required: the script file name without the extension, in lowercase. A new text with the same `id` replaces the old one |
| `text`   | Shown in the menu bar, cut to about 15 characters. Without it the URL clears the text with this `id` |
| `detail` | Optional full text for the menu |
| `until`  | Optional end time in Unix seconds, at most a year ahead |
| `pid`    | Optional process; the text disappears soon after the process exits |

Values are percent-encoded. A text with neither `until` nor `pid` disappears an hour after its last update. The
others come back if Odd Frog restarts before they end.

The menu bar shows the text whose `id` appeared last, and `+2` after it means two more. The menu lists them all.
Clicking one opens the launcher with its script, ready for an argument such as `stop`; nothing runs until you
press Return. A text whose `id` matches no script in the script folders cannot be clicked. Hide Script Status removes the texts and
does not stop the scripts. Odd Frog keeps up to 10 texts and drops the oldest.

### Signing and permissions

`SIGN` defaults to an ad-hoc signature (`-`). Rebuilding changes that identity and can invalidate
macOS Accessibility, Calendar, Reminders, and notification access, even if System Settings still
shows them enabled. For a stable identity, create a self-signed code-signing certificate in Keychain Access →
Certificate Assistant → Create a Certificate… (certificate type "Code Signing", name e.g.
`OddFrog Dev`), then pass it to any target: `make run SIGN="OddFrog Dev"` or
`SIGN="OddFrog Dev" scripts/release.sh`. If access stops working after an ad-hoc rebuild, remove
Odd Frog from the relevant privacy pane and add the rebuilt app again.

## App icon

The original frog artwork and all macOS icon sizes can be regenerated with
`swift scripts/generate-icon.swift`. The generated `Resources/AppIcon.icns` is included in
normal builds, so running the generator is only necessary when changing the artwork.
