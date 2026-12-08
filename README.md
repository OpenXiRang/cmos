# cmos

Motorola MC146818 / QEMU `mc146818rtc` RTC & NVRAM controller IP (`RegIf` APB4 slave).

## Features

- Standard indexed register access (`INDEX` `0x00` / `DATA` `0x04`): seconds/minutes/hours, alarm registers, `REG_A`..`REG_D`, and NVRAM bytes (`0x0E..nvramBytes-1`).
- Configurable BCD vs Binary mode (`REG_B.DM` / `bcd` feature), alarm match interrupt (`REG_C.AF`), and read-to-clear `REG_C`.
