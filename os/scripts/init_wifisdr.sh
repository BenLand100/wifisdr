#!/bin/sh
# ==============================================================================
# WiFiSDR Initialization & Daemon Service Script for MicroZed Linux
# Installed to /etc/init.d/S90wifisdr to run on boot
# ==============================================================================

DAEMON_NAME="rtl_tcp_server"
DAEMON_PATH="/usr/bin/rtl_tcp_server"
PID_FILE="/var/run/rtl_tcp_server.pid"
LOG_FILE="/var/log/rtl_tcp.log"
UART_DEV="/dev/ttyPS1"
PORT=1234
BIND_ADDR="0.0.0.0"

start() {
    echo "[WiFiSDR] Initializing MicroZed WiFiSDR system..."

    # 1. Set CPU Frequency Governor to performance to prevent DMA latency hiccups
    if [ -d /sys/devices/system/cpu/cpu0/cpufreq ]; then
        echo performance > /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || true
        echo performance > /sys/devices/system/cpu/cpu1/cpufreq/scaling_governor 2>/dev/null || true
        echo "[WiFiSDR] CPU frequency set to performance mode."
    fi

    # 2. Load UIO driver & configure device permissions
    modprobe uio_pdrv_genirq of_id="generic-uio" 2>/dev/null || true
    chmod 666 /dev/uio* 2>/dev/null || true
    chmod 660 /dev/mem 2>/dev/null || true

    # 3. Ensure Ethernet is configured & network buffers tuned for Gigabit streaming
    sysctl -w net.core.wmem_max=16777216 >/dev/null 2>&1 || true
    sysctl -w net.core.rmem_max=16777216 >/dev/null 2>&1 || true
    sysctl -w net.core.wmem_default=4194304 >/dev/null 2>&1 || true
    sysctl -w net.core.rmem_default=4194304 >/dev/null 2>&1 || true
    sysctl -w net.ipv4.tcp_wmem="4096 4194304 16777216" >/dev/null 2>&1 || true
    sysctl -w net.ipv4.tcp_rmem="4096 4194304 16777216" >/dev/null 2>&1 || true
    sysctl -w net.core.netdev_max_backlog=10000 >/dev/null 2>&1 || true

    if ! ifconfig eth0 2>/dev/null | grep -q "inet "; then
        echo "[WiFiSDR] Configuring eth0 via DHCP (with static fallback 192.168.1.100)..."
        udhcpc -i eth0 -n -t 5 -q 2>/dev/null || ifconfig eth0 192.168.1.100 netmask 255.255.255.0 up
    fi

    # 4. Ensure SSH daemon (Dropbear or OpenSSH) is running
    if ! pidof "dropbear" >/dev/null 2>&1 && ! pidof "sshd" >/dev/null 2>&1; then
        echo "[WiFiSDR] Starting Dropbear SSH daemon..."
        dropbear -B -R 2>/dev/null || /etc/init.d/dropbear start 2>/dev/null || true
    fi

    # 5. Initialize ESP32-S3 into Streaming State over UART0 (EMIO /dev/ttyPS1)
    echo "[WiFiSDR] Initializing ESP32-S3 radio link via UART ($UART_DEV)..."
    if [ -c "$UART_DEV" ] && [ -x /usr/bin/wifisdr-ctl ]; then
        # Ping ESP32 over UART
        PONG=$(/usr/bin/wifisdr-ctl --esp-ping 2>&1 | grep "PONG" || true)
        if [ -z "$PONG" ]; then
            echo "[WiFiSDR] ESP32 not responding, pulsing hardware reset line..."
            /usr/bin/wifisdr-ctl --esp-reset >/dev/null 2>&1 || true
            sleep 1
        fi

        # Ensure ESP32 is in standby ready state (rtl_tcp_server will command START on connect)
        echo "[WiFiSDR] Ensuring ESP32 is in standby ready state..."
        /usr/bin/wifisdr-ctl --esp-stop >/dev/null 2>&1 || true
        usleep 200000 2>/dev/null || sleep 1

        # Query and display ESP32 radio status
        ESP_STAT=$(/usr/bin/wifisdr-ctl --esp-status 2>&1 | grep "STATUS:" || true)
        if [ -n "$ESP_STAT" ]; then
            echo "[WiFiSDR] ESP32 Radio: $ESP_STAT"
        else
            echo "[WiFiSDR] Warning: Could not retrieve ESP32 status."
        fi
    else
        echo "[WiFiSDR] Warning: $UART_DEV or /usr/bin/wifisdr-ctl not found; skipping ESP32 UART init."
    fi

    # 6. Start rtl_tcp_server daemon for SoapySDR / RTL-TCP clients
    if [ -x "$DAEMON_PATH" ]; then
        if pidof "$DAEMON_NAME" >/dev/null 2>&1; then
            echo "[WiFiSDR] $DAEMON_NAME is already running (PID: $(pidof $DAEMON_NAME))."
        else
            echo "[WiFiSDR] Starting $DAEMON_NAME on $BIND_ADDR:$PORT..."
            start-stop-daemon -S -b -m -p "$PID_FILE" \
                -x /bin/sh -- -c "exec $DAEMON_PATH -a $BIND_ADDR -p $PORT -u $UART_DEV >> $LOG_FILE 2>&1"
            usleep 100000 2>/dev/null || sleep 1
            if pidof "$DAEMON_NAME" >/dev/null 2>&1; then
                echo "[WiFiSDR] $DAEMON_NAME running (PID: $(cat $PID_FILE 2>/dev/null || pidof $DAEMON_NAME))."
            else
                echo "[WiFiSDR] Error: Failed to start $DAEMON_NAME! Check $LOG_FILE."
            fi
        fi
    else
        echo "[WiFiSDR] Warning: $DAEMON_PATH binary not found."
    fi

    IP_ADDR=$(ifconfig eth0 2>/dev/null | grep 'inet ' | awk '{print $2}' | sed 's/addr://')
    echo "[WiFiSDR] System initialization complete."
    echo "[WiFiSDR] MicroZed IP: ${IP_ADDR:-unknown}"
    echo "[WiFiSDR] RTL-TCP & SoapySDR listening on $BIND_ADDR:$PORT"
}

stop() {
    echo "[WiFiSDR] Stopping WiFiSDR services..."
    if pidof "$DAEMON_NAME" >/dev/null 2>&1; then
        echo "[WiFiSDR] Stopping $DAEMON_NAME..."
        if [ -f "$PID_FILE" ]; then
            start-stop-daemon -K -q -p "$PID_FILE" 2>/dev/null || true
            rm -f "$PID_FILE"
        fi
        killall -q "$DAEMON_NAME" 2>/dev/null || true
    fi

    if [ -c "$UART_DEV" ] && [ -x /usr/bin/wifisdr-ctl ]; then
        echo "[WiFiSDR] Stopping ESP32 radio streaming..."
        /usr/bin/wifisdr-ctl --esp-stop >/dev/null 2>&1 || true
    fi
    echo "[WiFiSDR] Stopped."
}

status() {
    echo "======================================================="
    echo " WiFiSDR System Service Status"
    echo "-------------------------------------------------------"
    IP_ADDR=$(ifconfig eth0 2>/dev/null | grep 'inet ' | awk '{print $2}' | sed 's/addr://')
    echo "MicroZed IP:     ${IP_ADDR:-unknown}"
    if pidof "$DAEMON_NAME" >/dev/null 2>&1; then
        echo "$DAEMON_NAME: RUNNING (PID $(pidof $DAEMON_NAME))"
    else
        echo "$DAEMON_NAME: STOPPED"
    fi
    echo "-------------------------------------------------------"
    if [ -c "$UART_DEV" ] && [ -x /usr/bin/wifisdr-ctl ]; then
        echo "ESP32 UART Link ($UART_DEV):"
        /usr/bin/wifisdr-ctl --esp-status 2>/dev/null || true
    fi
    echo "-------------------------------------------------------"
    if [ -x /usr/bin/wifisdr-ctl ]; then
        /usr/bin/wifisdr-ctl --status 2>/dev/null || true
    fi
    echo "======================================================="
}

case "$1" in
    start)
        start
        ;;
    stop)
        stop
        ;;
    restart)
        stop
        sleep 1
        start
        ;;
    status)
        status
        ;;
    *)
        start
        ;;
esac
