# Exp/Weight + Stab Gain Live

An Ethos Suite dashboard widget that combines a live Aileron/Elevator/Rudder **Expo + Weight** editor with live **Stab Gain** and **Auto-Level Gain/Offset** control for a stabilizer receiver, over S.Port telemetry — all in one widget tile, switched between with a tab bar.

## What it does

Four tabs, five pages (SELF LEVEL and OFFSET share one tab slot):

- **EXPO** — live Expo % per channel (Aileron/Elevator/Rudder), with a small response-curve preview next to each value. Writes directly into three Model Vars.
- **WEIGHT** — live mixer Weight % per channel, same layout. Writes into three more Model Vars.
- **STABILIZATION** — live Stab 1 rate gain (Aileron/Elevator/Rudder) read and written over S.Port telemetry, mirrored automatically to a second stab board (Stab 2) if one is present, with its own presence indicator (see Usage).
- **SELF LEVEL / OFFSET** — one tab slot, two pages: tap once for Auto-Level **Gain**, tap again (while already on a Level page) to flip to Auto-Level **Offset**.

All five pages keep updating in the background regardless of which one is on screen, so switching tabs never shows stale data.

### How values reach the model

- **EXPO/WEIGHT** write straight into six Model Vars — no Lua curve/source management needed on the model side. You assign those Vars as the source for the matching mix field, once, during setup.
- **STABILIZATION/SELF LEVEL** read and write the stabilizer receiver's registers live, gated by a **LIVE WRITE** arm switch that defaults **off** and auto-disarms if the telemetry link drops. Reconnecting re-reads Stab 1, Auto-Level Gain, and Offset fresh from the receiver.

## Requirements

- Ethos Suite firmware with dashboard/widget support.
- A stabilizer receiver on S.Port telemetry, for the STABILIZATION/SELF LEVEL pages.
- A dashboard zone at least **560×280**.

## Installation

1. Copy this folder to `radio/scripts/RatesExpStb/` on the transmitter (internal storage, not an SD card, on most Ethos radios — connect via USB and copy to the `RADIO` drive). No icon file is needed; that's only a system-tool requirement, not a widget one.
2. Add it to a dashboard layout as a widget tile (at least 560×280).
3. **Create the Vars** — go to `Model > Vars`. Create one Var, then use **Clone** (not "Add new Var" six times — cloning is the confirmed-consistent method) to make the other five. Name them exactly:

   | Var name | Controls | Range |
   |---|---|---|
   | `Aileron Expo` | Aileron Expo | 0–100 |
   | `Elevator Expo` | Elevator Expo | 0–100 |
   | `Rudder Expo` | Rudder Expo | 0–100 |
   | `Aileron Rates` | Aileron mix Weight | 0–100 |
   | `Elevator Rates` | Elevator mix Weight | 0–100 |
   | `Rudder Rates` | Rudder mix Weight | 0–100 |

   All six must exist before "Var" appears as a selectable source type in the mix field picker. These names contain spaces — unverified against this radio's Var name character limits; if Ethos rejects a space, use the widget's options page (step 5 below) to remap the slot to whatever name you actually created.

4. **Assign the Vars in mixes** — go to `Model > Mixes`. For Aileron, Elevator, and Rudder, long-press the Curve/Expo field and the Weight field and pick the matching Var:

   | Channel | Curve (Expo) field | Weight field |
   |---|---|---|
   | Aileron | `Aileron Expo` | `Aileron Rates` |
   | Elevator | `Elevator Expo` | `Elevator Rates` |
   | Rudder | `Rudder Expo` | `Rudder Rates` |

   Double-check every row against this table — a Var wired into the wrong field can produce a subtly wrong response curve or no output at all, and the widget's own display has no way to detect that its Var was assigned to the wrong mix field.

5. If your Var names don't match the defaults above, open the widget's **options page** (tap anywhere on the tile that isn't a tab or a value cell — margins/footer) to remap which Var each Expo/Weight slot writes to. This mapping is saved to `varemapping.cfg` inside this same folder.

## Usage

- Tap a cell's upper half to increase, lower half to decrease; hold for auto-repeat.
- On EXPO/WEIGHT, edits commit to the Var when you lift your finger, not while dragging.
- On the STAB pages, cells stay locked until their register has been read at least once; toggle **LIVE WRITE** in the header before edits are sent to the receiver, and confirm link status (also shown in the header) before relying on it.
- **MOD: INT/EXT** in the STAB pages' header selects which RF module's telemetry link to read from.
- The STABILIZATION page shows a **STAB 2** status line above the AIL/ELE/RUD row: *mirrored OK* (a second stab board responded and is receiving Stab 1's gain), *not detected* (no response — fine if you only run one board), or *checking...* while it's still being verified. This is independent of whether Stab 1 itself is working.

## Notes

- Only one Ethos system tool/widget options page can be open at a time; this widget's options page (Var slot mapping) is reached via an unclaimed tap on the tile, not a dedicated button.
- Key events (scroll knob, ENTER) don't reach this widget — touch only.
