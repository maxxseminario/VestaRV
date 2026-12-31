# Firmware rules

The hardware does not enforce these rules. The first table is for chips generated from the current RTL, the
second for the fabricated Myshkin chip.

## Current RTL

| Block | Rule | If broken |
|---|---|---|
| SPI0 flash window | Disable interrupts and do not halt with the debugger while code runs from flash | The core restarts before the instruction has arrived and executes a wrong word |
| SPI0 flash window | After clearing `SPIFEN`, wait for `SPIBUSY` = 0 before setting it again | The rest of the old frame goes out in the new read; reads return wrong words |
| I2C | Change between master and slave only while `I2CBS` = 0 | The slave starts in the middle of a transfer and can pull SDA low over other devices |
| I2C | As master, set `I2CMDIV` to 2 or higher | The input filter can miss the port's own STOP; `I2CBS` stays 1 and the next START waits |
| I2C | Write `I2CMDIV` only while `I2CMCB` = 0 and `I2CMST` = 0 | Short pulses on the master clock |
| NFC | Do not change the `PxAFS` field of P5.0 (`NFC_CLK`) while `NFCEN` = 1 | A false edge on the NFC clock |

## Myshkin

| Block | Rule |
|---|---|
| SPI0 flash window | Disable interrupts while code runs from flash |
| SPI0 flash window | Build the code without the C extension; read data only with `lw` at multiples of 4 |
| SPI0 flash window | Same source for MCLK and SMCLK, and MCLK not slower than SMCLK |
| SPI | Wait for `SPIBUSY` = 0 before clearing `SPIEN` |
| I2C | Change between master and slave only while `I2CBS` = 0 |
| I2C | Write `I2CMDIV` only while `I2CMCB` = 0 and `I2CMST` = 0 |

Myshkin has no NFC block, no debug halt and no I2C input filter, so those rules do not apply to it. The reasons and
all other defects are in the errata section of the [Myshkin TRM](../implementations/asic/myshkin-2025-11/docs/TRM.pdf).
