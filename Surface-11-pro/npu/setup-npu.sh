#!/usr/bin/env bash
# Invoked by the Surface dispatcher after checking the hardware.
set -euo pipefail
shopt -s nullglob

mode=$1
fail() { echo "NPU: $*" >&2; exit 1; }
packages=(linux-firmware-intel intel-npu-driver intel-npu-compiler)

if [[ $mode == npu ]]; then
    sudo pacman -S --needed "${packages[@]}"
    if [[ ! -d /sys/bus/pci/drivers/intel_vpu ]]; then
        sudo modprobe intel_vpu
    fi
    sudo udevadm control --reload-rules
    sudo udevadm trigger --action=add --subsystem-match=accel
    sudo udevadm settle --timeout=10
fi

device=
for entry in /sys/class/accel/accel*; do
    driver=$(readlink -- "$entry/device/driver") || continue
    [[ ${driver##*/} == intel_vpu ]] || continue
    device=/dev/accel/${entry##*/}
    break
done
[[ -n $device ]] || fail 'No Intel NPU accelerator registered. Check the kernel log for intel_vpu and firmware errors.'
echo "NPU: intel_vpu registered ${device##*/} in sysfs."
if ! pacman -Q "${packages[@]}"; then
    fail 'Install the missing packages with install-surface11.sh npu.'
fi
[[ -c $device ]] || fail "$device is unavailable. Run the check in the host desktop session."
[[ -r $device && -w $device ]] || fail "This session cannot access $device. Check its permissions and render group membership."

# Run one upstream test that submits work and checks the timestamp written by the NPU.
test=CommandTimestamp.AppendGlobalTimestampAndSynchronize
if ! result=$(timeout 30s intel-npu-umd-test --config none --gtest_color=no --gtest_filter="$test" 2>&1); then
    printf '%s\n' "$result" >&2
    fail 'The Level Zero hardware test failed. After a firmware update, reboot and run npu-check again.'
fi
printf '%s\n' "$result"
[[ $result == *"[       OK ] $test"* ]] || fail 'The hardware test did not run successfully.'
echo 'NPU: Level Zero command submission passed.'
