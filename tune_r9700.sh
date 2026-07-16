#!/bin/bash

# --- GPU DISCOVERY ---
get_gpu_list() {
    local gpu_list=""
    for card_dir in /sys/class/drm/card[0-9]*; do
        [ -d "$card_dir/device" ] || continue
        local pci_addr
        pci_addr=$(basename "$(readlink -f "$card_dir/device")")
        local vendor
        vendor=$(cat "$card_dir/device/vendor" 2>/dev/null)
        # AMD/ATI vendor ID
        if [ "$vendor" = "0x1002" ]; then
            local card_name
            card_name=$(basename "$card_dir")
            local gpu_name
            gpu_name=$(cat "$card_dir/device/unique_id" 2>/dev/null || echo "$card_name")
            gpu_list+="$pci_addr $card_name\n"
        fi
    done
    echo -e "$gpu_list" | sed '/^$/d'
}

# --- USAGE / HELP ---
show_help() {
    echo "Usage: $0 <PCI_ID|all> [UNDERVOLT] [POWER_LIMIT_W]"
    echo ""
    echo "Apply GPU undervolt and power limit tuning."
    echo ""
    echo "Arguments:"
    echo "  PCI_ID        PCI address of the GPU (e.g., 0000:07:00.0)"
    echo "  all           Apply tuning to all detected AMD GPUs"
    echo "  UNDERVOLT     Offset in mV (default: -88)"
    echo "  POWER_LIMIT_W Power limit in watts (default: 330)"
    echo ""
    echo "Available GPUs:"
    local gpu_list
    gpu_list=$(get_gpu_list)
    if [ -n "$gpu_list" ]; then
        while IFS= read -r line; do
            local addr name
            addr=$(echo "$line" | awk '{print $1}')
            name=$(echo "$line" | awk '{print $2}')
            echo "  $addr  ($name)"
        done <<< "$gpu_list"
    else
        echo "  (no AMD GPUs detected)"
    fi
    echo ""
    echo "Examples:"
    echo "  $0 0000:07:00.0"
    echo "  $0 all -75 315"
    echo "  $0 all -88 330"
}

# Check for help or no arguments
if [ $# -eq 0 ] || [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
    show_help
    exit 1
fi

# --- CONFIGURATION ---
TARGET="$1"
UNDERVOLT="${2:-88}"
POWER_LIMIT_W="${3:-330}"
# ---------------------

# Normalize undervolt: strip leading '-' for internal use, store as absolute
UV_ABS=${UNDERVOLT#-}

# Collect target PCI addresses
TARGETS=""
if [ "$TARGET" = "all" ]; then
    gpu_list=$(get_gpu_list)
    if [ -z "$gpu_list" ]; then
        echo "Error: No AMD GPUs detected."
        exit 1
    fi
    while IFS= read -r line; do
        addr=$(echo "$line" | awk '{print $1}')
        TARGETS+="$addr "
    done <<< "$gpu_list"
else
    # Validate PCI_ID format (basic check: must look like 0000:XX:XX.X)
    if ! echo "$TARGET" | grep -qE '^0000:[0-9a-fA-F]{2}:[0-9a-fA-F]{2}\.[0-9a-fA-F]$'; then
        echo "Error: Invalid PCI ID format '$TARGET'."
        echo "Expected format: 0000:XX:XX.X (e.g., 0000:07:00.0)"
        exit 1
    fi
    TARGETS="$TARGET"
fi

# Validate undervolt is numeric
if ! echo "$UV_ABS" | grep -qE '^[0-9]+$'; then
    echo "Error: Undervolt must be a number (e.g., -88 or 88)."
    exit 1
fi

# Validate power limit is numeric
if ! echo "$POWER_LIMIT_W" | grep -qE '^[0-9]+$'; then
    echo "Error: Power limit must be a number in watts (e.g., 330)."
    exit 1
fi

POWER_CAP_MICROWATTS=$((POWER_LIMIT_W * 1000000))

echo "Undervolt: -$UV_ABS mV | Power limit: ${POWER_LIMIT_W}W"
echo ""

# --- APPLY TUNING ---
for PCI_ID in $TARGETS; do

# 1. Robustly Find the Card Name (e.g., card1) directly from the PCI Bus
# We look inside the PCI device's 'drm' folder for a folder starting with 'card' followed only by numbers.
if [ ! -d "/sys/bus/pci/devices/$PCI_ID/drm" ]; then
    echo "Error: PCI Device $PCI_ID not found or has no DRM driver attached."
    continue
fi

# This finds 'card1' but ignores 'card1-DP-6'
CARD_NAME=$(ls "/sys/bus/pci/devices/$PCI_ID/drm" | grep -E '^card[0-9]+$' | head -n 1)

if [ -z "$CARD_NAME" ]; then
    echo "Error: Could not determine card name for $PCI_ID"
    continue
fi

# Construct the clean path (e.g., /sys/class/drm/card1)
CARD_PATH="/sys/class/drm/$CARD_NAME"

echo "Tuning GPU: $CARD_NAME (at $CARD_PATH)..."

# 2. Force Manual Performance Level (Required for UV)
# We use 'tee' without pipe to ensure exact errors are caught, but your 'echo | sudo tee' method is fine.
echo "manual" | sudo tee "$CARD_PATH/device/power_dpm_force_performance_level" > /dev/null
if [ $? -ne 0 ]; then echo "Failed to set Manual mode. Check permissions/path."; continue; fi

# 3. Apply Undervolt
echo "vo -$UV_ABS" | sudo tee "$CARD_PATH/device/pp_od_clk_voltage" > /dev/null
echo "c" | sudo tee "$CARD_PATH/device/pp_od_clk_voltage" > /dev/null
echo "Applied Undervolt (-${UV_ABS}mV)"

# 4. Set Power Limit
# Find the hwmon directory strictly inside the device
HWMON_DIR=$(find "$CARD_PATH/device/hwmon" -mindepth 1 -maxdepth 1 -type d -name "hwmon*" | head -n 1)
if [ -n "$HWMON_DIR" ] && [ -e "$HWMON_DIR/power1_cap" ]; then
    if echo "$POWER_CAP_MICROWATTS" | sudo tee "$HWMON_DIR/power1_cap" > /dev/null; then
        echo "Applied Power Limit (${POWER_LIMIT_W}W)"
    else
        echo "Error: Failed to apply Power Limit."
    fi
else
    echo "Error: Could not find writable power1_cap under hwmon."
fi
echo ""
done
