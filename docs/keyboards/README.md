# Keyboards

One file per keyboard, named by its USB id, `<vendor>-<product>.md`: what it is,
which firmware was tested, and what TrafficLight relies on. Two boards sold under
one name can differ, and the id is what the code matches.

There is no setting for which keyboard you have. TrafficLight reads the id from
the keyboard when it is plugged in, finds it in the table in
[`src/keyboards.m`](../../src/keyboards.m), and offers only what that entry says
the keyboard has. Settings it keeps for a keyboard are saved under its id, so two
keyboards never get each other's.

| id | keyboard | ring | knob | backlight | single keys |
|---|---|---|---|---|---|
| [`6212:0210`](6212-0210.md) | Angry Miao ATM 98 | yes | yes | yes | yes |

The number pad needs no entry here. It works with any keyboard, because it uses
ordinary hot keys and never talks to the keyboard itself.

## Adding one

1. Find the id: `hidutil list`, columns *VendorID* and *ProductID*.
2. Look for a second entry with the same id, usage page `65376` (`0xFF60`) and
   usage `97` (`0x61`). That is the raw HID interface VIA uses. Without it, none
   of this applies.
3. Read before writing, and note every value you find: the lighting on channels 2
   and 3 (`08 <channel> <field>`) and the knob on each layer
   (`14 <layer> <knob> <direction>`).
4. Copy [`6212-0210.md`](6212-0210.md) and fill it in. Say what was tested and what
   was not. Leave the serial number out.
5. Add an entry to the table in [`src/keyboards.m`](../../src/keyboards.m): the ids,
   the two lighting channels, how many layers the knob has, and, if it can colour
   single keys, the effect that plays them and where its lights run. Leave out what
   the keyboard does not have; a 0 hides that part of the menu. Colouring single
   keys also needs the command that stores them, which is the maker's own: the one
   in [`src/ring.m`](../../src/ring.m) is the ATM 98's.
6. Add the id to the table above, run `test/run.sh`, and try each feature with the
   keyboard plugged in.
