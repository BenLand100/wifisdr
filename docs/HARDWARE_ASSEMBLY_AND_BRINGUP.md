# Hardware Assembly & First Boot Bring-up Guide

This document describes the physical wiring, jumper configuration, power-up sequence, and remote SSH verification procedure for the assembled **WiFiSDR** hardware stack.

---

## 1. Safety Checks & Jumper Settings

### MicroZed I/O Bank Voltage (`VCCO_34`):
> [!CAUTION]
> MicroZed PL I/O banks support configurable voltages (1.8V, 2.5V, 3.3V).
> The ESP32-S3 GPIO outputs operate at **3.3V (`LVCMOS33`)**.
> You **MUST** ensure the Bank 34 jumper on the MBCC-BK0 carrier board is set to **3.3V**. Connecting 3.3V signals to a bank configured for 1.8V will permanently damage the Zynq-7000 FPGA I/O buffers!

* **MBCC-BK0 Bank 34 Jumper**: Set to **3.3V** (`LVCMOS33`).

### MicroZed Boot Mode Jumpers (`JP1`, `JP2`, `JP3`):
To boot from the MicroSD card, set the three jumpers on the MicroZed SOM as follows:

| Jumper | Setting | Zynq MIO Boot Mode Pin |
|---|---|---|
| **JP1** | **1-2** (GND) | MIO[4] = Low |
| **JP2** | **2-3** (3.3V) | MIO[5] = High |
| **JP3** | **2-3** (3.3V) | MIO[3] = High |

*(Pattern: **`1-2, 2-3, 2-3`** selects MicroSD card boot).*

---

## 2. Physical Interconnect: ESP32-S3 to MBCC-BK0 Header J5

Connect the ESP32-S3 development board to the MicroZed MBCC-BK0 breakout card on **Header J5** (Bank 34). Keep jumper wires short (< 10 cm / 4 in) to preserve signal integrity at 240 Mbps.

### Pinout Mapping Table:

| Signal Name | ESP32-S3 Pin | MBCC-BK0 Header J5 Pin | Zynq Package Pin | Zynq Function |
|---|---|---|---|---|
| **Forwarded Clock** | **GPIO 41** | **J5.3** | **`U18`** | `IO_L12P_T1_MRCC_34` (Master Reference Clock) |
| **Lane 0, Bit 0** | GPIO 4 | J5.4 | `U19` | `IO_L12N_T1_MRCC_34` |
| **Lane 0, Bit 1** | GPIO 5 | J5.5 | `T14` | `IO_L5P_T0_34` |
| **Lane 0, Bit 2** | GPIO 6 | J5.6 | `T15` | `IO_L5N_T0_34` |
| **Lane 0, Bit 3** | GPIO 7 | J5.7 | `P14` | `IO_L6P_T0_34` |
| **Lane 0, Bit 4** | GPIO 15 | J5.8 | `R14` | `IO_L6N_T0_VREF_34` |
| **Lane 0, Bit 5** | GPIO 16 | J5.9 | `N15` | `IO_L8P_T1_34` |
| **Lane 0, Bit 6** | GPIO 17 | J5.10 | `N16` | `IO_L8N_T1_34` |
| **Lane 0, Bit 7** | GPIO 18 | J5.11 | `P15` | `IO_L10P_T1_34` |
| **Lane 1, Bit 0** | GPIO 3 | J5.12 | `P16` | `IO_L10N_T1_34` |
| **Lane 1, Bit 1** | GPIO 46 | J5.13 | `V15` | `IO_L11P_T1_SRCC_34` |
| **Lane 1, Bit 2** | GPIO 9 | J5.14 | `W15` | `IO_L11N_T1_SRCC_34` |
| **Lane 1, Bit 3** | GPIO 10 | J5.15 | `T16` | `IO_L9P_T1_DQS_34` |
| **Lane 1, Bit 4** | GPIO 11 | J5.16 | `U17` | `IO_L9N_T1_DQS_34` |
| **Lane 1, Bit 5** | GPIO 12 | J5.17 | `V16` | `IO_L7P_T1_34` |
| **Lane 1, Bit 6** | GPIO 13 | J5.18 | `W16` | `IO_L7N_T1_34` |
| **Lane 1, Bit 7** | GPIO 14 | J5.19 | `R16` | `IO_L4P_T0_34` |
| **UART TX (MZ -> ESP)**| GPIO 44 (RX) | J5.21 | **`U14`** | `IO_L2P_T0_34` |
| **UART RX (ESP -> MZ)**| GPIO 43 (TX) | J5.22 | **`U15`** | `IO_L2N_T0_34` |
| **ESP Reset (`CHIP_PU`)**| **EN / RST** | J5.20 | **`U13`** | `IO_L3P_T0_DQS_34` (PL Hardware Reset Control) |
| **Common Ground** | **GND** | **J5.1 or J5.2** | **GND** | Digital Ground Reference |

> [!IMPORTANT]
> Always ensure a solid **Common Ground (`GND`)** connection between the ESP32 and the MicroZed.

---

## 3. Power-On & First Boot Sequence

1. **Insert MicroSD Card**:
   Insert the card populated via `./os/scripts/populate_sdcard.sh` into the MicroZed MicroSD slot (underside of the SOM).
2. **Connect Ethernet**:
   Connect a Cat5e or Cat6 Ethernet cable from the MicroZed RJ45 jack to your network router, switch, or host PC.
3. **Connect Power**:
   Connect a 5V 2A+ Micro-USB cable to the MicroZed USB power/UART port (`J2`).
4. **Observe LEDs**:
   * **D1 (Green)**: MicroZed PS Power Good turns ON immediately.
   * **D2 (Blue / Green)**: MicroZed PL Done turns ON once the FSBL loads `BOOT.BIN` and programs the FPGA bitstream (~1 second).

---

## 4. Establishing Remote Connection over SSH

### IP Address Discovery:
By default, the Buildroot startup script requests a dynamic IP via DHCP. If no DHCP server is found within 5 seconds, it falls back to static IP **`192.168.1.100`**.

Check your router DHCP leases, or ping the fallback IP:
```bash
ping 192.168.1.100
```

### SSH Login:
Connect via SSH using Dropbear:
```bash
ssh root@192.168.1.100
```
* **Default Username**: `root`
* **Default Password**: `root`

---

## 5. Target Sanity Check & Self-Test

Once logged into the MicroZed Linux terminal, run the installed diagnostic suite:

```bash
# 1. Run automated self-test across all pattern modes:
wifisdr-diag

# 2. Inspect PL status registers and hardware reset line:
wifisdr-ctl --status

# 3. Test hardware reset pulse to the ESP32:
wifisdr-ctl --esp-reset

# 4. Verify DMA ring buffer operation:
wifisdr-capture --count 50 --verify
```

When all tests report `HEALTHY`, the hardware assembly and OS bringup are complete and verified!
