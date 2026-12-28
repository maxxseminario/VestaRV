# Forth terminal on a Raspberry Pi 4

`rv4th_terminal.py` connects the keyboard to the Forth prompt of the Myshkin chip over the UART of the Pi. The chip
runs its Forth ROM instead of the program in the flash when BOOT (P1.7) is low at reset. It then prints
`myshkin rv4th-rom!` at 115200 baud, 8N1, and a `>` prompt.

## Wiring

| Chip pad | Pi header |
|---|---|
| P2.4, TX0 | Pin 10, GPIO15, RXD0 |
| P2.5, RX0 | Pin 8, GPIO14, TXD0 |
| GND | Pin 6 |
| `resetn`, optional | Pin 11, GPIO17 |
| BOOT through the inverter on the board, optional | Pin 12, GPIO18 |

Both sides use 3.3 V. A 1 kΩ resistor in series with TX is a cheap protection.

## Setup, once

By default Bluetooth uses the UART. Add to `/boot/firmware/config.txt` (`/boot/config.txt` on older images):

```ini
enable_uart=1
dtoverlay=disable-bt
```

```sh
sudo usermod -aG dialout,gpio $USER
sudo apt install python3-serial python3-gpiozero   # gpiozero only for the pin options
sudo reboot
```

## Use

```sh
python3 rv4th_terminal.py --reset-pin 17
```

| Option | Default | Meaning |
|---|---|---|
| `-p`, `--port` | `/dev/ttyAMA0` | Serial device |
| `-b`, `--baud` | `115200` | Baud rate |
| `--reset-pin BCM` | none | Pulses `resetn` at the start. Without it, hold BOOT and press reset by hand |
| `--boot-pin BCM` | `18` | Held high for the session; `0` turns it off |
| `--log FILE` | none | Appends all input and output |

Ctrl-C or Ctrl-D exits. To try:

```
123 0x04C00 !      write 123 to 0x04C00
0x04C00 @ .        read it back: 123
-500 75689 * .     multiply: -37844500
3 1 clk .          measure the MCU clock
```

## Problems

| Symptom | Check |
|---|---|
| Cannot open `/dev/ttyAMA0` | The two lines in `config.txt`, the reboot, the group `dialout` |
| Nothing after reset | BOOT low during reset, chip TX to Pi RX and the reverse, baud rate |
| Every character appears twice | Turn the serial console off: `sudo raspi-config`, Interface Options, Serial Port, console off, hardware on |
