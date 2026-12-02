#!/usr/bin/env bash
# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

#
# Boots an EFI system partition directory in QEMU with OVMF firmware.
#
#   run-qemu.sh <arch> <esp-directory> [--debug] [[--copy] disk-image]...
#
# Serial output (the kernel debug log) appears on this terminal. A USB
# tablet is attached, so the pointer moves in and out of the window
# without being captured (the display server takes absolute positions).
# With --debug QEMU waits for GDB on localhost:1234. MEMORY sets the
# machine's memory (8G by default: the browser on real sites needs it).
# A disk image after --copy is not booted itself but a fresh copy of it
# (<name>-session.img), so the session leaves it as it was: the test
# disk, which the tests expect as built (its orphans, its journals to
# replay). SERIAL2 attaches a second serial port, COM2 (/dev/serial1 for
# programs; the first stays the kernel's), to a QEMU character device:
# SERIAL2=tcp:127.0.0.1:5555,server=on,wait=off (connect with nc or
# socat), SERIAL2=pty (a host terminal device), or SERIAL2=pipe:NAME
# with NAME.in and NAME.out one FIFO, which loops it back to itself.

set -euo pipefail

architecture="$1"
esp_directory="$2"
debug_mode=""
copy_next_image=""
extra_disk_images=()
for argument in "${@:3}"; do
    if [[ "$argument" == "--debug" ]]; then
        debug_mode="--debug"
    elif [[ "$argument" == "--copy" ]]; then
        copy_next_image="yes"
    elif [[ -n "$copy_next_image" ]]; then
        session_image="${argument%.img}-session.img"
        cp -f "$argument" "$session_image"
        extra_disk_images+=("$session_image")
        copy_next_image=""
    else
        extra_disk_images+=("$argument")
    fi
done

find_first_existing_file() {
    for candidate in "$@"; do
        if [[ -f "$candidate" ]]; then
            echo "$candidate"
            return 0
        fi
    done
    return 1
}

case "$architecture" in
    amd64)
        qemu_binary=qemu-system-x86_64
        firmware_code=$(find_first_existing_file \
            /usr/share/edk2/x64/OVMF_CODE.4m.fd \
            /usr/share/OVMF/x64/OVMF_CODE.4m.fd \
            /usr/share/OVMF/OVMF_CODE.fd \
            /usr/share/ovmf/OVMF.fd) || { echo "OVMF firmware not found"; exit 1; }
        firmware_variables_template=$(find_first_existing_file \
            /usr/share/edk2/x64/OVMF_VARS.4m.fd \
            /usr/share/OVMF/x64/OVMF_VARS.4m.fd \
            /usr/share/OVMF/OVMF_VARS.fd) || { echo "OVMF variable store not found"; exit 1; }
        if [[ "${ACCEL:-}" == kvm ]]; then
            machine_arguments=(-machine q35 -accel kvm -cpu host)
        else
            machine_arguments=(-machine q35 -cpu max)
        fi
        ;;
    *)
        echo "Unsupported architecture: $architecture"
        exit 1
        ;;
esac

build_directory=$(dirname "$esp_directory")
firmware_variables="$build_directory/OVMF_VARS.fd"
if [[ ! -f "$firmware_variables" ]]; then
    cp "$firmware_variables_template" "$firmware_variables"
fi

extra_arguments=()
for disk_image in "${extra_disk_images[@]}"; do
    extra_arguments+=(-drive format=raw,file="$disk_image")
done
if [[ "$debug_mode" == "--debug" ]]; then
    extra_arguments+=(-s -S)
    echo "Waiting for GDB: gdb $build_directory/kernel.elf -ex 'target remote :1234'"
fi

# Sound: an HD Audio controller with an output and a microphone, played
# through PipeWire or PulseAudio when this QEMU has that backend
# (packages qemu-audio-pipewire / qemu-audio-pa), otherwise recorded to
# a WAV file in the build folder (AUDIO=none leaves sound out).
audio_arguments=()
if [[ "${AUDIO:-}" != none ]]; then
    audio_backends=$("$qemu_binary" -audiodev help 2>/dev/null)
    if grep -qx pipewire <<< "$audio_backends"; then
        audio_arguments=(-audiodev pipewire,id=sound0 -audiodev pipewire,id=microphone0)
    elif grep -qx pa <<< "$audio_backends"; then
        audio_arguments=(-audiodev pa,id=sound0 -audiodev pa,id=microphone0)
    else
        echo "QEMU has no PipeWire or PulseAudio backend: sound goes to $build_directory/run-audio.wav"
        audio_arguments=(-audiodev wav,id=sound0,path="$build_directory/run-audio.wav"
            -audiodev none,id=microphone0)
    fi
    audio_arguments+=(-device intel-hda -device hda-output,audiodev=sound0
        -device hda-micro,audiodev=microphone0)
fi

serial2_arguments=()
if [[ -n "${SERIAL2:-}" ]]; then
    serial2_arguments=(-serial "$SERIAL2")
fi

exec "$qemu_binary" \
    "${machine_arguments[@]}" \
    -m "${MEMORY:-8G}" \
    -smp ${PROCESSORS:-4} \
    -drive if=pflash,format=raw,readonly=on,file="$firmware_code" \
    -drive if=pflash,format=raw,file="$firmware_variables" \
    -drive format=raw,file=fat:rw:"$esp_directory" \
    -serial stdio \
    "${serial2_arguments[@]}" \
    -no-reboot \
    -device qemu-xhci,id=xhci \
    -device usb-tablet,bus=xhci.0 \
    -netdev user,id=net0 \
    -device virtio-net-pci,netdev=net0 \
    -netdev user,id=net1 -device e1000e,netdev=net1 \
    -netdev user,id=net2 -device e1000,netdev=net2 \
    -netdev user,id=net3 -device rtl8139,netdev=net3 \
    "${audio_arguments[@]}" \
    "${extra_arguments[@]}"
