<div align="center">

<img src="docs/icon.png" width="120" alt="StayAwake">

# StayAwake

**Keep your Mac awake with the lid closed, automatically, only while Claude Code is actually working.**

<img src="docs/panel.png" width="330" alt="The StayAwake panel: following Claude Code with 1 session and 5 agents working, live 5h and 7d usage bars with reset countdowns">

</div>

## Why

Close the lid and your Mac sleeps, whatever it was in the middle of. `caffeinate`
does not help: it holds off *idle* sleep, but closing the lid overrides power
assertions. The only thing that works is `pmset disablesleep`, which needs root
and is easy to leave switched on by accident, quietly draining your battery for
days.

StayAwake drives that flag from the menu bar, and can drive it for you.

## Auto mode

Turn on **Follow Claude Code** and the Mac stays awake exactly while Claude Code
is working, then hands sleep back when it finishes.

A process check cannot do this. The `claude` process stays alive the whole time
a session sits idle at the prompt, so "running" and "working" are different
things. StayAwake installs Claude Code hooks instead:

| Event | Action | Meaning |
|---|---|---|
| `UserPromptSubmit` | acquire | a turn started |
| `SubagentStart` | acquire | background agent started |
| `PostToolUse` | acquire | still working, keeps the claim young |
| `Stop` | release | turn finished |
| `StopFailure` | release | turn died: API error, usage limit |
| `SubagentStop` | release | background agent finished |
| `SessionEnd` | release | session gone |

Each working session writes a claim file, and sleep is held while any claim
exists. Claims are counted, sessions and background subagents separately, so
several sessions overlap correctly and a main-loop `Stop` cannot pull sleep out
from under an agent that is still running. Every claim records the process id
of the claude instance it belongs to, so a session that is killed hard or
crashes is pruned within seconds rather than after a timeout.

Sleep is handed back after **5 minutes of quiet**, not instantly. A turn ending
is not the same as you being done, and the grace covers the gap between turns so
a scheduled follow-up does not land on a sleeping machine.

An idle session deliberately holds nothing. A session waiting at the prompt is
finished, even though `claude` is still running.

**You outrank auto mode.** Turning Keep awake off by hand while Claude is
working pauses auto mode for the current work, and the panel says so; the next
fresh turn re-engages it. Without this the toggle would flip itself back on
within seconds of you switching it off.

### Local models

Auto mode also holds while **Ollama** is generating, which no hook sees when
it happens outside a Claude Code turn: a script calling Ollama from a
background shell, a batch that outlives the turn that started it, a chat
client. The panel says "Ollama working", or "1 session + Ollama working".
(Claude Code pointed at Ollama with `ANTHROPIC_BASE_URL` is still Claude Code,
and its hooks hold sleep as usual.)

A model merely being loaded holds nothing. Ollama keeps a model in memory for
its keep_alive after the last request (5 minutes by default, forever if so
configured), so neither its API nor its runner process can tell working from
loaded. StayAwake measures the time the runner actually spends computing: the
GPU time the Metal driver accounts per process, with CPU time as the fallback.
At 10% of a 20-second window it counts as working, so a one-second blip does
not hold, and a batch with short pauses between requests stays held. After the
last request the usual grace applies.

Follows the Follow Claude Code switch, and can be turned off on its own in
Settings. Other runtimes can be added by exact process name (untested, only
Ollama has been measured):

```sh
defaults write cz.sebastiankucera.stayawake localModelProcesses -array ollama llama-server
```

### MagSafe light

With the lid shut nothing on the Mac says whether it is awake on purpose. The
MagSafe light can: while auto mode holds sleep for work, it **blinks in the
colour macOS gives it**, orange while the battery is still charging and green
once it is full or held at a charge limit, the same rule macOS applies, so it
means exactly what it does with the lid open. When the work ends it goes
steady again.
So a blinking light means "agents working, awake on purpose", and the colour
still tells you the charge.

Settings › MagSafe light picks when: **Lid closed** (the default: with the lid
open the screen already says what is going on), **Always**, or **Off**. The
light only shows while charging over MagSafe.

The light is SMC key `ACLC`, which only root may write. Setup installs a small
helper, `stayawake-led`, into root-owned `/Library/PrivilegedHelperTools` and
grants it exactly `blink` and `reset` through the same sudoers rule as the
sleep flag. It is never run from inside the app bundle, which anything running
as you could replace. The helper rewrites the key every second, since the SMC
and macOS rewrite it on every charger reconnect and charge-state change. The
app stops it by closing its input, and a crashed app closes it too. Every way
out hands the light back to macOS, so it cannot be left blinking.

(The glowing Apple logo on newer lids would be the obvious choice, but macOS's
brightness service turns it off whenever the lid closes, with no way for an app
to override it.)

## Install

Download the DMG from [Releases](../../releases), drag StayAwake to
Applications, and launch it.

First run opens a three-step setup:

1. **Allow sleep control.** One administrator prompt installs a sudoers rule
   granting your user exactly `pmset -a disablesleep 1` and `... 0`,
   `pmset schedule wake` and `cancel` for auto-resume, and the MagSafe light
   helper's `blink` and `reset`, and nothing else. Without it, every change to
   the sleep flag would pop an authentication dialog, which makes auto mode
   unusable.
2. **Connect Claude Code.** Adds the six hooks above to
   `~/.claude/settings.json`. Your existing hooks are preserved; only entries
   mentioning `stayawake-claim` are touched, and the file is backed up first.
3. **Launch at login.** Without this the app stops running after a restart and
   auto mode silently stops working, because the hooks keep writing claims that
   nobody reads.

Every step is idempotent and re-runnable from the panel.

## Safety

**Battery guard.** Below 20% on battery, StayAwake hands sleep back even if
Claude is working, and sleeps the Mac if the lid is shut. It outranks both auto
mode and a manual hold, because it is the one rule that protects the machine
from the app. Toggleable.

**Thermal guard.** A lid-shut Mac with a build running has nowhere to put the
heat. StayAwake watches macOS's own thermal pressure (nominal, fair, serious,
critical: the signal the system throttles on) and at *serious* hands sleep
back even while Claude is working, sleeping the Mac if the lid is shut, exactly
like the battery guard. The panel row shows the hottest CPU sensor, read from
the SMC, next to the pressure level. In Settings the trigger can be raised to
*critical*, or set as a fixed temperature of that sensor (70–105 °C, holding
again only once it has cooled 5° below the limit). The pressure levels are
what macOS itself throttles on, so they stay the default; a fixed temperature
is stricter but chip-specific. Toggleable.

**Quit restores sleep.** Leaving the flag set is the failure this app exists to
prevent, so quitting turns it back off.

**Recent activity.** The panel lists the last hold, release and sleep events
with times and reasons, so "did it actually work while I was away?" is a glance
rather than an archaeology session in `pmset -g log`.

**Usage limits.** A Claude usage limit is account-wide: when one session hits
it, nothing can work, so holding the Mac awake for it is pure battery drain.
When a turn dies on the limit, StayAwake sweeps every claim and the panel shows
"Claude usage limit hit · resets 3am" until fresh work proves the limit lifted.
Detection is deliberately conservative: only a failed turn triggers it, so a
conversation that merely mentions limits cannot.

**Resume after limit (optional).** Claude Code continues an interrupted
session by itself when the limit resets (its "Continue automatically at usage
limit" setting, on by default since 2.1.234), but only if it is awake to see
the reset: it queues the continuation 30–90 seconds after the reset, and a
process that wakes from a long sleep to find that moment already past parks
the session on "press enter to continue" instead. So with "Resume after limit"
on, StayAwake schedules a hardware RTC wake **3 minutes before** the reset and
holds sleep off for 15 minutes so the continuation can get going. From there
auto mode takes over: the continued work's own hooks hold the Mac awake until
it finishes, then the usual grace hands sleep back. StayAwake resumes and
re-prompts nothing itself, so nothing runs unattended that Claude Code would
not have run anyway. Off by default, because it schedules hardware wakes. The
panel warns when Claude Code's own auto-continue or Follow Claude Code is off,
since the wake serves nothing without them.

**Live usage bars.** The panel shows the 5-hour and 7-day windows as Claude
Code itself reports them, with live reset countdowns. These percentages ride
the statusline stream and exist nowhere else — no hook carries them — so setup
wraps your statusline command with a `tee` that copies each payload to a file
on its way through. Your statusline sees the same input and renders the same
output; StayAwake reads the copy. Only installed when you already have a
statusline configured, and the section hides itself when there is no feed.

**An honest status row.** Battery, power source and the sleep flag are read
in-process from IOKit, the same sources the menu bar battery flyout uses, and
plug/unplug pushes an immediate refresh. The row distinguishes on battery (with
time left), charging (with time to full), charged, and plugged-in-but-holding.
The "plug in or it will drain" warning appears only below twice the guard
threshold; a warning shown at 96% is noise that teaches you to ignore it. If
the app's own readings ever go stale, the row says so instead of showing old
numbers.

## Clawd Island

[Clawd Island](https://github.com/Rektoooooo/clawd-island), a Dynamic Island for Claude Code, shows
StayAwake in the open island ("Awake", "Sleeps in 4:12") with a menu for Keep awake and Follow
Claude Code, and turns the battery and heat guards and resume wakes into island alerts. While the
island runs, StayAwake's menu bar icon steps aside (Settings › General › Panel); opening StayAwake
again shows its Settings.

They stay two apps on purpose: the sleep hold must never depend on the island staying up.

The link is small and documented, protocol v1:

- **State**: `~/Library/Application Support/StayAwake/state.json`, rewritten when it changes, then
  the distributed notification `cz.sebastiankucera.stayawake.stateChanged`. Dates are Unix
  seconds. Fields: `sleepDisabled`, `holding`, `holdKind` (work, hand, resume, none),
  `followClaudeCode`, `pausedByHand`, `workLabel`, `releaseAt`, `batteryGuard`, `thermalGuard`,
  `usageLimitResetAt`, `resumeAt`.
- **Commands**: the distributed notification `cz.sebastiankucera.stayawake.command` with
  `action` `keepAwake` / `followClaudeCode` (and a Bool `value`) or `openPanel`. They take the
  same paths as the panel's switches, so the guards and the auto-mode pause apply unchanged. Any
  local process could post one, but it grants nothing new: anything running as you can already
  run the pmset commands the sudoers rule allows.

## Settings

Settings… in the panel opens a sidebar-style window: **General** (launch at
login, grace period, local models, battery and thermal guard thresholds, panel options),
**Auto-resume** (the wake, and what it relies on), **MagSafe light**, **Setup**, and **About**. Everything applies live — the app reads
these keys on every use, so there is no Save and no restart.

Every setting is also scriptable, same keys, same domain:

```sh
defaults write cz.sebastiankucera.stayawake graceSeconds 120         # default 300
defaults write cz.sebastiankucera.stayawake followLocalModels -bool false
defaults write cz.sebastiankucera.stayawake magSafeBlink always        # lidClosed (default), always, off
defaults write cz.sebastiankucera.stayawake batteryThreshold 30      # default 20
defaults write cz.sebastiankucera.stayawake thermalGuard -bool false
defaults write cz.sebastiankucera.stayawake thermalTrigger critical  # serious (default), critical, temperature
defaults write cz.sebastiankucera.stayawake thermalTemperature 90    # °C, used with thermalTrigger temperature; default 95
defaults write cz.sebastiankucera.stayawake showUsageLimits -bool false
defaults write cz.sebastiankucera.stayawake debugHeartbeat -bool true
```

## Things worth knowing

**While sleep is disabled, the Apple menu's Sleep item will not work either.**
The flag is system wide, not lid specific.

**Releasing the flag is not enough to put a lid-shut Mac to sleep.** Clamshell
sleep fires on the lid-close *event*; clearing `disablesleep` afterwards never
replays it, and idle sleep does not cover it because browsers, `coreaudiod` and
`caffeinate` routinely hold idle-sleep assertions. So when auto mode releases
with the lid shut, StayAwake also calls `pmset sleepnow`. It skips that when an
external display is attached, since a shut lid plus a monitor means the machine
is in use.

This one was found the hard way: a lid closed with a session working, the
session died at 14:11, the flag correctly released at 14:16, and the Mac then
sat awake on battery until 16:32, draining 50% to 35%. The release worked.
Nothing turned it into actual sleep.

**The panel is an `NSPopover` from an `NSStatusItem`, not SwiftUI's
`MenuBarExtra`.** MenuBarExtra produced three distinct bug classes here: it did
not re-render on state changes (the panel went hours stale), it never made its
window key (dimmed switches, swallowed first clicks), and the re-render used to
paper over the first problem re-fired switch actions, flipping toggles the user
had just set. A popover becomes key on its own and hosts SwiftUI normally.
Related lesson, learned the same night: never probe disk or spawn a subprocess
inside a SwiftUI render pass. It corrupts the update graph (`AttributeGraph:
cycle detected`) and dropped state updates show up as UI that lies.

## Build from source

```sh
./tools/install.sh     # build, install to /Applications, relaunch
./build.sh             # build in place only
./tools/make-dmg.sh    # package, sign and notarise a release
```

`build.sh` signs with a Developer ID Application certificate when one is in the
keychain, applying the hardened runtime and a secure timestamp, and falls back
to ad-hoc otherwise. Releasing needs notarisation credentials stored once:

```sh
xcrun notarytool store-credentials notary \
  --apple-id <apple-id> --team-id <team-id> --password <app-specific-password>
```

The app and the DMG are notarised separately, on purpose: stapling only the DMG
leaves the copy dragged into /Applications without a ticket of its own, and a
first launch while offline can fail.

No Xcode project: a handful of Swift files compiled with `swiftc` into a bundle.

| File | Purpose |
|---|---|
| `StayAwake.swift` | app entry: `NSStatusItem`, the popover, app delegate |
| `Panel.swift` | the dropdown panel |
| `SettingsView.swift` | the settings window: sidebar, tabs, About |
| `SettingsWindow.swift` | settings window host |
| `SetupView.swift` | onboarding, embedded as the Setup tab |
| `Resume.swift` | auto-resume's pending wake, persisted across sleep |
| `Setup.swift` | sudoers rule, LED helper and hook installation |
| `Icon.swift` | menu bar art loading |
| `Power.swift` | `pmset` state, auto mode, guards, auto-resume, IOKit reads |
| `SMC.swift` | the AppleSMC user client, shared by the app and the LED helper |
| `Thermal.swift` | thermal pressure labels and the SMC temperature reader |
| `LocalModels.swift` | local model activity from per-process GPU and CPU time |
| `MagSafeLED.swift` | the LED helper's path, version and SMC key, shared by app and helper |
| `MagSafeLight.swift` | the app's side of the MagSafe light: runs and stops the helper |
| `MagSafeHelper.swift` | `stayawake-led`, the root helper that blinks the MagSafe light |
| `Claims.swift` | claim store shared by app and hook helper |
| `ClaimTool.swift` | `stayawake-claim`, invoked by hooks |
| `Activity.swift` | the recent-events log |
| `Login.swift` | login item registration |

### The artwork

Masters live in `Assets/source/`. After editing either state:

```sh
python3 tools/make-icons.py && ./build.sh
```

The generator does two things that are easy to miss. The sleeping master is an
opaque white body, invisible on a light menu bar, so it is converted to a
template mask and tinted by macOS. And art is placed by its **optical** centre,
not its bounding box: the creature's head is dense while its legs are thin
outlines, so a geometrically centred icon carries its weight high and visibly
sits above its neighbours.

### Testing

`STAYAWAKE_CLAUDE_DIR` points the hook writing at a scratch copy of
`settings.json` instead of your live one. `STAYAWAKE_SUPPORT_DIR` does the
same for the claim store, so `stayawake-claim` can be fed synthetic hook
payloads without sweeping the live claims (setting `HOME` is not enough;
Foundation resolves Application Support from the account, not the
environment).

## License

MIT
