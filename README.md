# Omalights

Your desk follows your desktop. Change the Omarchy theme and every device you own — lights,
keyboards, LED matrices, e-ink displays — takes a colour from that theme.

![The room following the theme](demo.gif)

![The panel](preview.png)

## Install

```bash
omarchy plugin add https://github.com/williavs/omalights --enable
```

If the icon does not appear in your bar, place it:

```bash
omarchy bar put io.github.williavs.theme-lights
```

Open the panel once and it writes an empty `devices.json` with the config format documented
inside it. Nothing is driven until you add a device.

Update later with `omarchy plugin update io.github.williavs.theme-lights`, remove with
`omarchy plugin remove io.github.williavs.theme-lights`.

## What it needs

Nothing you do not already have. Every command it runs is either part of Omarchy itself
(`omarchy`, `omarchy-theme-color`) or guaranteed on any Arch system: `curl` is a dependency
of `pacman`, `wl-clipboard` and `python` are in Omarchy's base package list, and the rest is
coreutils and glibc. Python is used for exactly one thing — writing the registry, below —
because it is the one job a shell cannot do safely. It writes no log file of its own —
`journalctl --user | grep theme-lights` is the log.

Its shell snippets contain no bashisms — `shellcheck -s sh` passes clean on every one — so a
system where `/bin/sh` is not bash behaves identically. They do use `head -c`, which is a
coreutils extension rather than POSIX `head`; coreutils is a required Arch package, and
busybox implements it too.

The registry can hold a device credential — a Home Assistant token normally lives in the URL
or body of an entry — so its directory is kept at `0700` and the file at `0600`, re-applied
on every write. The write is done by `registry-write.py`: it opens the directory once,
checks through that descriptor that it is yours, and creates a random `0600` temp file and
renames it into place relative to that same descriptor — so nothing can be swapped in
between a check and its use. A symlink at either the directory or the file is refused
rather than followed, so if you manage that path with a symlinking dotfiles tool (stow, for
instance), keep it a real directory; chezmoi copies and is fine.

## Before you paste someone else's config

**An `exec` entry runs a command on your machine every time the theme changes.** Plugins share
the long-running Omarchy shell process and run unsandboxed with your full user permissions, so
a command in `devices.json` can do anything you can do.

For a file you wrote yourself that is no more dangerous than your shell config. The risk is
that this plugin *encourages sharing recipes* — and a recipe is executable. Treat a
`devices.json` entry from a forum post, a README, or an AI answer exactly as you would treat a
shell script from the same source:

- Read the `exec` array before enabling it. Every entry arrives **paused** for this reason.
- Prefer `url` over `exec` where a device offers both. A URL sends a request; a command runs code.
- Be specific about what you paste into an agent: ask it to write an entry for *your* hardware,
  and read the result before unpausing it.

The plugin cannot make this safe for you. It only guarantees that nothing runs until you press
resume.

## What it is

A broadcaster, not a light driver. On every theme change the plugin sends the theme's
colours to whatever you point it at. It knows nothing about Bluetooth, Zigbee, Hue or
Matter on purpose — Home Assistant, WLED and friends already do that far better than this
ever could, and every one of them takes an HTTP call.

If it is reachable by an HTTP request or a shell command, it can follow your theme.

## First run

The first time the panel opens it writes an empty `devices.json` with the whole config
format documented inside it. **It ships no example devices on purpose.** An `exec` entry
runs a command on your machine every time the theme changes, and installing anything that
runs — even paused, even one click away — before you asked for it is not a reasonable
default. A list of examples would also read as the hardware this plugin supports, which is
the opposite of the point.

Until something is being driven, the panel offers three ways in:

- **Edit devices.json** — opens the file in your editor. The instructions are in it.
- **Set up with my agent** — hands the job to whichever coding agent Omarchy is configured
  for, with the entire config format in the prompt. Prefer this: an agent can look up the
  right endpoint for hardware this plugin has never heard of and `curl` it to check the
  light really changes before writing anything.
- **Copy prompt** — the same text on your clipboard, for an agent you already have open.

They disappear once a device is serving the theme.

There is deliberately no device scanner. A scanner can only find hardware someone thought to
support, which would quietly split the world into blessed devices and everything else. A URL
or a command accepts anything.

## Adding a light

Edit `~/.config/io.github.williavs.theme-lights/devices.json`. A light is a **name** and
**somewhere to send the colour**:

```json
{
  "devices": [
    { "name": "Living room",
      "url": "http://homeassistant.local:8123/api/services/light/turn_on",
      "method": "POST",
      "body": "{\"entity_id\":\"light.living_room\",\"rgb_color\":[{r},{g},{b}]}" },

    { "name": "Desk strip",
      "url": "http://wled.local/json/state",
      "body": "{\"seg\":[{\"col\":[[{r},{g},{b}]]}]}" },

    { "name": "Lamp A",
      "url": "http://lamp-bridge.local/set?lamp=cf&color={color}" },

    { "name": "Keyboard",
      "exec": ["theme-keyboard", "{color}"] }
  ]
}
```

| field | meaning |
| --- | --- |
| `name` | shown in the panel |
| `url` | where to send it. No `body` → GET, `body` → POST |
| `body` | request body |
| `method` | override the method if you need to |
| `exec` | run a command instead of an HTTP call |
| `color` | which theme colour to follow (default `border`) |
| `serves` | what this device renders, in your words — `wallpaper`, `icons`, `bar logo` |
| `follow` | `true` to drive it. A new entry stays paused until you set this or press ▶ in the panel |

`serves` exists because the plugin can infer which theme *values* a command reads, but never
what it *draws* with them. A board repainting the wallpaper and a board drawing icons look
identical from here, so that one label is worth stating by hand — anything with a
`serves` shows it in place of a colour name.

`{color}` becomes `rrggbb`, and `{r}` `{g}` `{b}` become decimal 0-255 — the colour this
light was assigned. **Every other colour in the theme is also available by name**:
`{background}`, `{foreground}`, `{accent}`, `{red}`, `{magenta}`, and anything else the
theme's `colors.toml` defines. All of them are substituted in `url`, `body` and every
`exec` argument, so a device that needs more than one value can take what it needs instead
of being squeezed through a single colour.

A target that never mentions `{color}`/`{r}`/`{g}`/`{b}` is treated as following the whole
theme rather than one colour: it gets no colour picker, and it is left alone by Unify and
Spread. The panel names whichever theme values it does use — a device wired to
`{background}` and `{foreground}` reads `background + foreground` — falling back to
"whole theme" for one that reads the palette itself and takes no tokens at all.

The thumbnail beside the theme name is the theme's current wallpaper. Click it to cycle to
the next background this theme ships.

## The four controls on a row

| control | what it does |
| --- | --- |
| the **dot** | opens the theme palette — pick which colour this device follows |
| the **name** | click it to rename in place |
| **⏸ / ▶** | pause or resume — a paused device stays listed but stops being driven |
| **bulb** | flashes the light so you can tell which physical one it is |

Pausing writes `follow` to the registry, so it survives restarts; resuming pushes the
current colour immediately rather than waiting for the next theme change. The bulb doubles
as a repair: it ends by sending the device its correct colour, so a light that was switched
off during a theme change is fixed by flashing it.

You do not have to write this by hand. If you run a coding agent on this machine, tell it
what light you have and point it at this file — that is the intended way to add hardware
nobody has written an integration for.

## Choosing which colour a light follows

`color` is any key in the active theme's `colors.toml` — `accent`, `foreground`, `red`,
`green`, `blue`, `magenta`, `cyan`, `orange`, `yellow`, `muted` — plus `border`, the
window border colour, which is the default.

In the panel, click a light's swatch and the theme palette opens underneath it. Two
buttons in the section header do the whole room at once:

- **Unify** — every light follows the border colour
- **Spread** — each light gets a different colour of the same theme

## Every theme remembers its own arrangement

Colours are saved per theme, automatically. Arrange the room for Gruvbox, switch to
Rose Pine and arrange it differently there, and switching back to Gruvbox restores what you
had. There is no save step and no UI for it — it is simply what happens.

It lands in `devices.json` under `themes`:

```json
"themes": {
  "gruvbox":   { "Lamp A": "magenta", "Glow 5x5": "green" },
  "rose-pine": { "Lamp A": "red",     "Glow 5x5": "red" }
}
```

A theme you have never arranged falls back to each device's own `color` field, so a
hand-written config still works on day one. `follow` is deliberately NOT per theme —
pausing a light is about the light, not about which theme is active.

## While the screen is locked

Optional, and off unless you set it. `lockCommand` is run when the session locks and sent
`SIGTERM` when it unlocks, so a long-running command can hold the lights for the duration —
an idle animation, a dimmed state, everything off:

```json
"lockCommand": ["my-lock-lights"],
"lockService": "omarchy.lock"
```

`lockService` is the id of the lock plugin to watch, and only matters if you cloned the
stock one to customise your lock screen — check `omarchy plugin list` for your id. Without
a `lockCommand` none of this runs at all: no service is resolved and nothing is polled.

## Bluetooth lights

Raw BLE strips (ELK-BLEDOM and similar) have no hub, so something has to hold the BLE
connection near them. A desktop is the wrong host for that: BlueZ central management on a
shared, contended radio is unreliable, and a laptop moves and sleeps. Put a cheap ESP32
next to the lights running a BLE-to-HTTP bridge, then point a `url` at it.

Lights that already sit behind a hub (Hue, Home Assistant, WLED) need none of this.

## Notes

- `.local` hostnames are resolved once per session and reused. An mDNS lookup costs about
  5 seconds *every* call versus 0.1s by IP, which would otherwise leave the room lagging
  half a minute behind a theme change.
- Sends are serialised **per destination**, not globally. Several lights can sit behind one
  microcontroller and concurrent requests starve its HTTP server, so devices sharing a host
  take their turn — but a slow shell command has no reason to hold up a lamp, and doesn't.
  Anything you do in the panel jumps ahead of background broadcast work on its own device.
- A malformed entry is skipped rather than thrown, so a bad edit cannot break the bar. A
  `url` must be `http://` or `https://`; anything else is not a device.
- A body is sent as data, never read from a file: `@/some/path` goes over the wire as those
  characters, and a URL that begins with `-` is a URL, not a curl option.
- Every send has 15 seconds, then its whole process group gets `TERM`, then `KILL` 5 seconds
  later. `lockCommand` runs for as long as the session is locked and is torn down the same
  way on unlock, so a helper it spawned does not outlive the lock.
