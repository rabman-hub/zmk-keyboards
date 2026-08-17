# zmk-keyboards

Combined ZMK config repo for four keyboards, tracking ZMK main.

## Keyboards

| Keyboard | Origin repo | Shields |
|---|---|---|
| Charybdis Mini | rabman-hub/Chary-Mini-zmk | charybdis_left, charybdis_right |
| Anywhy Flake | TheSkyHeart/flake-zmk | anywhy_flake_left, anywhy_flake_right |
| Eyelash Corne (dongle) | TheSkyHeart/zmk-corne-dongle | eyeslash_corne_central_dongle, eyeslash_corne_peripheral_left/right |
| Eyelash Sofle (dongle) | TheSkyHeart/zmk-sofle-dongle | eyelash_sofle_central_dongle, eyelash_sofle_peripheral_left/right |

## Layout

- `boards/shields/<name>/` - shield definitions (all keyboards, unified root)
- `config/<name>.conf|.keymap|.json` - per-keyboard user config
- `config/west.yml` - merged west manifest (ZMK main + modules)
- `build.yaml` - combined GitHub Actions build matrix
- `keymap-drawer/` - rendered keymap diagrams

## Modules

- badjeff/zmk-pmw3610-driver - Charybdis trackball sensor
- GPeye/hammerbeam-slideshow - nice_view_custom shield for peripherals
- englmaxi/zmk-dongle-display - OLED display on the dongles
- tokyo2006/prospector-zmk-module (nice_nano_spi2) - Prospector status display
  adapter, built as extra artifacts for Charybdis right and Flake left

## Building

Push to GitHub and the Actions workflow builds every target in build.yaml.
Firmware artifacts appear on the workflow run page.
