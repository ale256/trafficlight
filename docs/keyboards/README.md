# Keyboards

One file per keyboard, named by its USB id, `<vendor>-<product>.md`: what it is,
which firmware was tested, and what TrafficLight relies on. Two boards sold under
one name can differ, and the id is what the code matches.

| id | keyboard | ring | knob | backlight |
|---|---|---|---|---|
| [`6212:0210`](6212-0210.md) | Angry Miao ATM 98 | yes | yes | yes |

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
5. The ids, channels and keycodes the code uses are the constants at the top of
   [`src/ring.m`](../../src/ring.m). They describe one keyboard today; a second one
   means turning them into a table.
