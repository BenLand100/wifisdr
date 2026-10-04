#!/bin/sh
# WiFiSDR Initialization & Daemon Startup Script for MicroZed Linux

set -e

echo "[WiFiSDR] Initializing MicroZed WiFiSDR system..."

# 1. Set CPU Governor to performance to prevent latency spikes during 80 MSPS DMA
if [ -d /sys/devices/system/cpu/cpu0/cpufreq ]; then
    echo performance > /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor || true
    echo performance > /sys/devices/system/cpu/cpu1/cpufreq/scaling_governor || true
    echo "[WiFiSDR] CPU frequency set to performance mode."
fi

# 2. Load UIO kernel driver if not compiled in
modprobe uio_pdrv_genirq of_id="generic-uio" 2>/dev/null || true

# 3. Fix permissions on UIO and /dev/mem
chmod 666 /dev/uio* 2>/dev/null || true
chmod 660 /dev/mem 2>/dev/null || true

# 4. Ensure Ethernet is configured
if ! ifconfig eth0 | grep -q "inet "; then
    echo "[WiFiSDR] Configuring eth0 via DHCP (with static fallback 192.168.1.100)..."
    udhcpc -i eth0 -n -t 5 -q || ifconfig eth0 192.168.1.100 netmask 255.255.255.0 up
fi

# 5. Ensure SSH (Dropbear or OpenSSH) is running
if ! pidof dropbear >/dev/null 2>&1 && ! pidof sshd >/dev/null 2>&1; then
    echo "[WiFiSDR] Starting Dropbear SSH daemon..."
    dropbear -B -R 2>/dev/null || /etc/init.d/dropbear start 2>/dev/null || true
fi

echo "[WiFiSDR] System ready. IP address: $(ifconfig eth0 | grep 'inet ' | awk '{print $2}' | sed 's/addr://')"
echo "[WiFiSDR] SSH server active on port 22."
echo "[WiFiSDR] WiFiSDR CLI tools available: wifisdr-ctl, wifisdr-capture, wifisdr-diag, rtl_tcp_server"
