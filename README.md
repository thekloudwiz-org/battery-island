# Battery Island

A small floating battery monitor for macOS. It sits just below the menu bar as a
black pill and expands on hover to show what the battery is really doing,
including the voltage of each individual cell.

<p>
  <img src="docs/collapsed.png" alt="Collapsed: charge ring, 51%, three cell bars and 32° temperature" width="420"><br>
  <img src="docs/expanded.png" alt="Expanded: charge ring, on battery, three cell voltages with a 313 mV spread shown in red, temperature, health, cycles and machine details" width="480">
</p>

## Why

macOS reports battery condition as "Normal" until the battery is well worn. It
says nothing about **cell balance**. A MacBook battery is several lithium-ion
cells in series. If one cell drifts away from the others, the Mac stops
charging as soon as that cell reaches its voltage limit, even when the battery
as a whole is far from full.

Battery Island was built while diagnosing exactly that: a MacBook that stopped
charging at 75% while macOS still called the battery Normal. The cause was one
cell sitting at its 4.35 V limit while the other two were 200 to 300 mV behind.
Battery Island puts those numbers on screen.

## What it shows

**Collapsed:** charge ring and percentage, a bar for each cell, and battery
temperature.

**Expanded** (hover; click to keep it open):

- Charge ring, with a moving arc while charging
- Status: *On battery*, *Charging*, *Fully charged*, or *Plugged in, not
  charging* with the reason (for example, a cell at its voltage limit)
- Time remaining and power draw in watts, plus charger wattage when plugged in
- Voltage of every cell and the spread between the highest and lowest
- Battery temperature, health (current maximum capacity against design
  capacity), cycle count, and macOS's thermal state for the machine
- Model, processor and macOS version

It refreshes every 5 seconds. Right-click it for options and to quit.

### Moving and hiding

- **Drag** it anywhere. It shrinks to the pill while you move it.
- Drop it near the **top, left or right edge** and it docks there, turning
  upright on the sides. After about two seconds without the pointer over it, it
  tucks away into a thin tab filled to the charge level. Point at the tab to
  bring it back.
- Drop it **anywhere else** and it stays put, always visible.
- **Click** to keep it open. It won't hide while it is pinned.
- Right-click to turn off auto-hide or move it back to the top centre.

It remembers its position and the auto-hide setting.

### Colours

| | Green | Amber | Red |
|---|---|---|---|
| Each cell, against the middle cell | within 30 mV | 30 to 100 mV | over 100 mV |
| Cell spread | under 30 mV | 30 to 100 mV | over 100 mV |
| Charge (on battery) | above 40% | 21 to 40% | 20% or less |
| Battery temperature | below 35 °C | 35 to 45 °C | 45 °C or more |
| Health | 80% or more | 70 to 79% | below 70% |
| Machine | Normal | Warm | Hot or Critical |

## Install

Needs macOS 13 or later and the Xcode Command Line Tools
(`xcode-select --install`).

```bash
git clone https://github.com/thekloudwiz-org/battery-island.git
cd battery-island
./install.sh
```

This builds a universal app (Apple Silicon and Intel), copies it to
`~/Applications`, starts it, and adds a login agent so it starts at every
login.

To remove it:

```bash
./uninstall.sh
```

To build without installing, run `./build.sh`. The app appears next to the
script.

## How it works

One Swift file, no dependencies. Readings come from two public macOS
interfaces:

- **IOKit power sources** (`IOPSCopyPowerSourcesInfo`) for the percentage and
  time estimate, the same figures the menu bar uses.
- **The `AppleSmartBattery` IORegistry entry** for cell voltages, temperature,
  current, cycle count, capacities and charger details.

It needs no permissions and makes no network requests. It stores only its
position and the auto-hide setting.

## Limitations

- Developed and tested on an Intel MacBook Pro (2019, three-cell battery).
  The build is universal, but the IORegistry fields can differ on Apple
  Silicon. Issues and pull requests with readings from other Macs are welcome.
- The pill starts on the display that holds the menu bar. Drag it to use another.
- On a Mac with no battery it shows "No battery found".

## Licence

[MIT](LICENSE)
