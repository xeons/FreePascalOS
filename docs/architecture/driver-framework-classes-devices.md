# Driver framework: device classes, graphics to guests (DRAFT design)

<!-- summary: DRAFT: the second half of the device class survey: graphics and display, backlight, sound, cameras, platform and system devices (RTC, watchdog, TPM, power, thermal, processors, suspend, IOMMU, firmware update, hardware errors), virtio, the driver gaps per target machine, what is out of scope -->

Status: **DRAFT.** The second half of the
[device class survey](driver-framework-classes.md) (buses, input,
storage and networking are there, with how to read the survey and the
summary of gaps), a part of the [driver framework](driver-framework.md)
design.

## Graphics and display

### Display and GPU

- **Linux:** `drivers/gpu/drm/` core (`drm_drv.c`, `drm_atomic.c`,
  `drm_gem.c`, `drm_prime.c`, `scheduler/sched_main.c`: MIT by their
  licence text; `display/drm_dp_mst_topology.c`: an older permissive
  notice of the same kind; `drm_panic.c` dual GPL-2.0/MIT), `amd/` (MIT), `i915/` and `xe/` (MIT),
  `nouveau/` (MIT), `drivers/gpu/nova-core/` (Rust, behaviour only),
  `vc4/` (behaviour only), `v3d/` (translate), `virtio/` (MIT);
  `Documentation/gpu/drm-kms.rst`, `drm-mm.rst`, `drm-uapi.rst`,
  `drm-kms-helpers.rst`, `amdgpu/`, `i915.rst`,
  `drm-usage-stats.rst`.
- **Today:** the graphics framework with KMS (atomic), buffer
  objects, sync objects, a scheduler, sharing
  (`kernel/drivers/graphics/Graphics.*`), the Intel Gen12 driver, the
  AMD driver in bring-up, virtio-gpu, the Bochs display
  (docs/architecture/display.md, docs/Graphics.md,
  docs/architecture/intel-graphics.md,
  docs/architecture/amd-graphics.md). No NVIDIA driver; none for the
  Pi's display and 3D (it runs on the firmware's framebuffer).
- **Framework:** a GPU is the best example of a driver that needs
  every framework mechanism:
  - **Function sub-nodes:** display audio (the HDMI and DisplayPort
    audio function, bound by the sound driver), the backlight, the
    I2C and AUX channels of its connectors (so a monitor's DDC/CI or a
    USB-C dock's controller can be reached), and on AMD the ACP and
    sensor fusion are separate PCI functions already.
  - **Composite nodes:** hybrid graphics. The panel is wired to the
    integrated GPU; the discrete one renders and hands buffers over.
    The pair, with the ACPI methods that power the discrete GPU
    (`_PR3`, or the vendors' `ATPX` and `_DSM` methods) and any mux,
    is described once so that each driver finds its partner, and so
    runtime power of the discrete GPU (off whenever nothing renders on
    it) is the framework's doing.
  - **Firmware:** dozens of files chosen by chip revision (AMD's
    PSP-loaded set, Intel's DMC, GuC and HuC), with candidate lists.
  - **The firmware framebuffer hand-over:** the boot console's
    framebuffer is a resource of the platform node; a GPU driver that
    starts takes it over explicitly, and if the driver fails or is
    stopped the console gets it back, so a failed GPU driver leaves a
    working (unaccelerated) screen rather than a black one.
  - **Display hot plug** (HPD interrupts, DisplayPort short pulses,
    MST topology changes) are device events of the connector; MST
    branch devices and their ports are sub-nodes.
- **Panel features:** variable refresh (the property exists in
  `Graphics.KmsProperties`; drivers must implement it per panel
  capability from EDID and DisplayID), HDR (static metadata, the
  output colour pipeline properties, 10-bit formats: not present
  today), panel self-refresh and its DisplayPort variants, adaptive
  backlight. Each is a KMS property the framework defines once and
  drivers implement; parity with Linux means the same property names
  and semantics, which is what lets Mesa and ported compositors work
  unchanged.
- **Power and recovery:** runtime power for a discrete GPU (D3cold);
  display power states; suspend and resume with display state
  restored from the atomic state the framework keeps. Recovery is the
  class with the most at stake. Detection: the scheduler's job
  timeout (a hung engine), the flip watchdog, the driver's own fault
  interrupts. Ladder, as Linux's amdgpu and i915 do it: reset the
  hung engine or queue and mark the guilty context lost (programs
  get `context lost` through the existing sync and context error
  paths, and well-behaved ones recreate their state); then a full
  GPU reset keeping display state where the hardware allows (mode-1
  or mode-2 reset on AMD, per-engine then global on Intel); then a
  bus-level reset and driver restart, after which the display server
  reopens the device and re-sets the mode; and if that fails the
  console takes the firmware framebuffer back. Linux's "wedged" event
  (the device needs a rebind or a bus reset) is the device event that
  tells the display server which of these happened. A GPU swap or
  restart keeps the display server alive: it must already handle its
  device going away (unplugging an external GPU).
- **User space sees:** `/dev/dri/cardN` and `renderDN` with Linux's
  ioctl surface, as now; per-process usage statistics.
- **Gap:** the display side of HDMI/DP audio (3a made the
  `display-audio` composite and the `Graphics.DisplayAudio` provider
  the Intel and AMD drivers register, but neither enables port audio
  or hands over ELD yet); AUX sub-nodes; the hybrid composite and
  discrete GPU runtime power; the framebuffer hand-back; HDR; the
  reset ladder wired into the framework; MST. NVIDIA (the MSI's RTX
  3060): the open kernel modules NVIDIA publishes are MIT/GPL dual
  and need NVIDIA's closed GSP firmware and user-space; Linux's own
  `nouveau`/`nova` path uses the same GSP firmware. Which to follow is
  an open question in the main note; until then the MSI runs on its
  Intel GPU, which drives the panel anyway. The Pi's display (`vc4`,
  GPL-2.0-only: behaviour only) and 3D (`v3d`) are later work.

### Backlight

- **Linux:** `drivers/video/backlight/backlight.c`,
  `drivers/gpu/drm/drm_panel_backlight_quirks.c` (behaviour only),
  `drivers/acpi/acpi_video.c` (translate), `video_detect.c` (GPL
  with no version stated: treated as behaviour only),
  `drivers/gpu/drm/amd/display/amdgpu_dm/amdgpu_dm_backlight.c`
  (MIT);
  `Documentation/gpu/backlight.rst`,
  `Documentation/ABI/testing/sysfs-class-backlight`.
- **Today:** `Io.Backlight` with back ends: ACPI video, AMD's panel
  (`AmdGpu.Backlight`), Intel's
  (docs/architecture/laptop-platform.md, "The backlight").
- **Framework:** the backlight class with one rule taken from Linux's
  `video_detect.c`: several drivers can offer a backlight for the
  same panel (ACPI video, the GPU's native control, a vendor EC
  method), and exactly one is right per machine. The choice is a
  ranked decision with a DMI quirk table (native when the GPU driver
  is bound and the firmware says Windows 8 or later behaviour, ACPI
  video otherwise, vendor where a quirk says so), made by the class,
  so that only one device is published. Panel quirks (minimum
  brightness values per panel) follow Linux's table.
- **Gap:** the arbitration as a framework rule rather than start
  order; brightness restored by the class after a GPU driver restart.

## Sound

- **Linux:** `sound/hda/controllers/intel.c`,
  `sound/hda/codecs/realtek/alc269.c`, `sound/hda/codecs/hdmi/hdmi.c`,
  `sound/soc/soc-core.c`, `sound/core/jack.c`, `sound/usb/`
  (translate), `sound/soc/sof/` and `sound/soc/amd/acp/` (dual
  GPL-2.0/BSD: translate), `sound/soc/amd/ps/pci-ps.c` (behaviour
  only), `drivers/soundwire/bus.c` (dual), `sound/soc/codecs/`
  (per file: `tas2781-i2c.c` behaviour only);
  `Documentation/sound/hd-audio/notes.rst`,
  `Documentation/sound/soc/dapm.rst`,
  `Documentation/sound/designs/jack-controls.rst`,
  `Documentation/driver-api/soundwire/summary.rst`.
- **Today:** `Io.AudioOutput`, `Io.AudioInput`, `Io.AudioStreams`,
  HD Audio with codecs (`Drivers.HdAudio*`), AC'97, AMD's ACP digital
  microphones (`Drivers.AcpPdm*`), the Pi's HDMI audio
  (`Drivers.HdmiAudio*`), USB audio class 1.0
  (docs/architecture/sound.md). No jack detection, no HDMI or
  DisplayPort audio on the PC GPUs, no DSP firmware (SOF), no
  SoundWire, no smart amplifiers.
- **Framework:** laptop sound is several chips that only work
  together, so the class is built on composite nodes:
  - A **sound card** is a composite of: a controller (the HD Audio
    controller, AMD's ACP, Intel's DSP), one or more **codecs** (on
    the HD Audio link, on SoundWire, or on I2C), **amplifiers** (smart
    amplifiers on I2C or SPI with their own firmware and calibration:
    Cirrus CS35L41, TI TAS2781, common in thin laptops), digital
    microphones, and the **machine description** that says how they
    are wired (from ACPI: the codec's subsystem identifier, `_DSD`
    properties, the NHLT table on Intel, AMD's ACP configuration
    flags, SoundWire's `_ADR` and MIPI DisCo properties). A machine
    driver, or a table-driven generic one, binds the composite. Until
    every part has a driver the card doesn't appear, and Device
    Manager says which part is missing: that answers the usual "no
    sound on this laptop" question directly.
  - The **HD Audio codec** layer keeps Linux's shape: a generic
    parser that builds paths from the codec's widget graph, plus a
    fix-up table keyed by codec and subsystem identifier (pin
    configurations, amplifier GPIOs, the hundreds of laptop quirks in
    `alc269.c`). Parity here is table parity.
  - **Jack detection:** unsolicited responses from the codec (or a
    GPIO, or the USB-C port's audio accessory mode) become jack
    events: headphones, headset microphone, line out, HDMI and
    DisplayPort presence with the monitor's audio capabilities (ELD).
    The sound framework switches outputs on them by policy.
  - **HDMI and DisplayPort audio** is a sub-node of the GPU
    (the audio function and its link to the display side for ELD and
    hot plug), bound by the HDMI codec driver.
  - **DSP firmware** (SOF on Intel and newer AMD): the controller
    driver loads the firmware and a **topology** file that describes
    the pipelines, both through the firmware service; streams are then
    set up by messages to the DSP. The alternative on AMD's Ryzen
    7040 (the Framework) is the non-DSP path Linux's `ps` driver
    takes: PDM microphones (exists) and SoundWire links driven
    directly. The Framework 16's speakers and headphone jack are
    driven today through the HD Audio driver, and its microphones
    through the ACP driver (docs/architecture/sound.md).
  - **SoundWire** is a bus: a controller (inside ACP or Intel's DSP)
    enumerates peripherals with identifiers (`sdw:` manufacturer,
    part, class), which codec drivers bind to.
  - **USB audio:** class 2.0 and the quirk table (`sound/usb/quirks.c`
    is mostly per-device fixes for clocks, sample rates and
    interface layout).
- **Power and recovery:** codecs and controllers runtime-suspend
  when no stream runs (with the click-free sequences Linux uses:
  power down widgets in order, keep the jack sense alive through the
  controller's wake). Recovery restarts streams at the current
  position; the mixer's settings are replayed by the class; a DSP
  firmware crash gets a dump through the health reporter and a
  firmware reload.
- **User space sees:** `/dev/audioN` as now, plus jack events and the
  card's parts in the device tree.
- **Gap:** (3a built codec sub-nodes with generic, Realtek and HDMI
  codec drivers, jacks as properties and events, the display-audio
  composite and ACP's microphones as a sub-node) the card composite
  of controller, codec, amplifiers and microphones; automute and
  headset mode; the display side of GPU audio; HD Audio fix-up parity
  beyond the Framework and MSI boards, USB audio 2.0, SoundWire and SOF (needed for the
  MSI only if its codec is not on the HD Audio link, which has to be
  checked on the machine; needed for many other current laptops).

## Cameras

- **Linux:** `drivers/media/usb/uvc/` (translate),
  `drivers/media/v4l2-core/v4l2-dev.c` (translate),
  `drivers/media/mc/mc-device.c`,
  `drivers/media/pci/intel/ipu6/`, `ipu-bridge.c`,
  `drivers/media/pci/intel/ivsc/`, `drivers/media/i2c/ov2740.c`
  (behaviour only), `drivers/platform/x86/intel/int3472/`;
  `Documentation/driver-api/media/camera-sensor.rst`,
  `Documentation/admin-guide/media/ipu6-isys.rst`,
  `Documentation/userspace-api/media/v4l/v4l2.rst`,
  `Documentation/userspace-api/media/mediactl/`.
- **Today:** the camera framework and its ABI, the USB video class
  driver (docs/architecture/cameras.md). The Framework's camera is a USB
  one; the MSI's is expected to be (to be confirmed on the machine).
- **Framework:** USB cameras move to user mode. **MIPI cameras**
  (Intel IPU6 and later, AMD's ISP in the newest laptops, the Pi's
  camera connector) are the hardest composite in consumer hardware:
  a sensor on I2C; its power, clock and reset described by a separate
  ACPI device (INT3472) or by device-tree regulators and clocks; a
  receiver (CSI-2) and an image signal processor in the SoC, needing
  firmware; sometimes a privacy or visual-sensing controller in
  between that must be asked before the sensor is reachable; a lens
  motor and a privacy LED. On Linux the kernel exposes the raw
  pipeline and a user-space library (libcamera) with per-sensor
  tuning files runs it; without that, images are raw Bayer data.
  The framework side is: composite nodes for the pipeline, the
  provider registry for the sensor's supplies, dependency links from
  the firmware's graph (`_DSD` port and endpoint properties, or the
  bridge Linux builds from the SSDB buffer). The processing side
  (demosaicing, exposure and white balance loops) would be a
  user-mode service feeding the existing camera ABI.
- **Power and recovery:** a camera with no opener is powered off
  entirely (sensor rails off, receiver suspended); the privacy LED is
  wired or driven with the stream, never separately controllable
  from the stream by a program. Recovery drops frames and restarts
  the stream with the client's mode.
- **Gap:** MIPI pipelines are **out of scope for now** (neither
  laptop target needs one; the Pi's camera is optional hardware),
  but the three mechanisms they need (composites, providers, links)
  are designed in for the other classes, so they are not precluded.

## Platform and system devices

### RTC

- **Linux:** `drivers/rtc/rtc-cmos.c` (translate), `drivers/rtc/class.c`,
  `drivers/acpi/acpi_tad.c`; `Documentation/admin-guide/rtc.rst`.
- **Today:** the wall clock reads and writes the CMOS clock
  (`Kernel.WallClock`, `CallHardwareClockOffset`); the Pi 5's RTC is
  reached how its board support does it.
- **Framework:** a tiny class: read time, set time, set and cancel an
  **alarm** that can wake the machine. Drivers: the PC CMOS clock
  (with the ACPI FADT's century and alarm fields), the ACPI time and
  alarm device, UEFI's time services as a fallback, I2C clock chips
  on boards. The wake alarm is what scheduled wake-ups (updates at
  night, an alarm clock) need.
- **Gap:** alarms; the class shape.

### Watchdog

- **Linux:** `drivers/watchdog/watchdog_core.c`, `sp5100_tco.c`,
  `iTCO_wdt.c` (translate);
  `Documentation/watchdog/watchdog-kernel-api.rst`.
- **Today:** `Io.Watchdog` with a policy thread, the Pi's and QEMU's
  i6300ESB drivers (docs/architecture/diagnostics.md, "Hardware
  watchdogs"). Nothing for the laptops' chipset watchdogs (AMD's
  SP5100-family TCO on the Framework, Intel's TCO on the MSI).
- **Framework:** as now; the drivers become function drivers. The
  watchdog must keep being fed through driver restarts and module
  swaps (the feeder is core code, not a driver thread), and is
  stopped or stretched across suspend.
- **Gap:** the two chipset drivers.

### TPM

- **Linux:** `drivers/char/tpm/tpm_crb.c`, `tpm_tis_core.c`,
  `tpm-interface.c` (behaviour only), `eventlog/`;
  `Documentation/security/tpm/`.
- **Today:** none.
- **Framework:** a function driver on the ACPI node (`MSFT0101`, with
  the TPM2 table choosing the interface): the command response buffer
  interface for firmware TPMs (AMD's in the PSP, Intel's PTT: what
  both laptop targets are expected to have), the FIFO (TIS) interface on discrete chips over LPC,
  SPI or I2C. It offers the kernel: send a command and get the
  response, serialized, with localities; and on top a small set of
  operations (extend a PCR, get random bytes, seal and unseal) for
  the kernel's own users. The firmware's event log (from the UEFI
  table) is kept for attestation.
- **Power and recovery:** `TPM2_Shutdown(STATE)` before suspend to
  RAM and `TPM2_Startup(STATE)` after, or keys sealed to PCRs stop
  unsealing; a TPM that times out is retried with the specification's
  timeouts and otherwise marked failed (there is no reset short of a
  platform reset).
- **User space sees:** a TPM device for root and a trusted service
  (the TSS's resource manager model: one service owns it and
  multiplexes sessions), not raw access for every program.
- **Gap:** all of it. Needed for disk encryption keys and for
  measured boot later; not a boot blocker.

### Hardware random numbers and crypto engines

- **Linux:** `drivers/char/hw_random/virtio-rng.c` (translate),
  `core.c` (GPL with no version stated: treated as behaviour only),
  `drivers/crypto/ccp/` (AMD's PSP and crypto
  coprocessor; behaviour only);
  `Documentation/admin-guide/hw_random.rst`.
- **Today:** `Kernel.Random` (a ChaCha20 generator) seeded from the
  processor's instructions; `/dev/random`.
- **Framework:** an **entropy source** registration: a driver offers
  a read routine and a quality estimate; the kernel's generator mixes
  from all of them (the TPM, virtio-rng, a platform's generator on
  ARM), never trusts one alone, and never blocks on them after its
  first seeding.
- **Crypto engines:** **out of scope.** On consumer hardware the
  processor's own instructions (AES-NI, SHA extensions, ARMv8
  cryptography) outrun the coprocessors, and the system's crypto is
  in libraries that use them. AMD's PSP matters as a firmware loader
  for the GPU and as the fTPM's home, not as a crypto engine.
- **Gap:** entropy source registration; virtio-rng.

### Power supplies and charging

- **Linux:** `drivers/power/supply/power_supply_core.c` (behaviour
  only), `cros_charge-control.c` (translate),
  `cros_usbpd-charger.c`, `drivers/acpi/battery.c`, `ac.c`;
  `Documentation/power/power_supply_class.rst`,
  `Documentation/ABI/testing/sysfs-class-power`.
- **Today:** ACPI batteries and AC, the Framework EC's charge limit
  (`Power.Platform`, `Drivers.FrameworkEc`), battery state in the
  platform ABI; gamepads report their own batteries.
- **Framework:** a **power supply** class: each supply has a kind
  (battery, mains, USB-C port, wireless, a peripheral's battery) and
  properties (status, capacity, energy or charge now and full and
  design, voltage, current or power, cycle count, health,
  temperature, technology, model, serial) and optional controls
  (charge thresholds, charge behaviour: auto, inhibit, force
  discharge). Sources: ACPI, EC drivers, the Type-C connector class
  (a port as a supply with its contract), HID devices and Bluetooth
  devices with battery reports. The system's "on battery" state and
  remaining time are computed by the class from all system supplies,
  which is what power policy (profiles, ASPM policy, display dimming)
  listens to.
- **Gap:** the class (today's battery state is one record for one
  battery); peripheral batteries.

### Thermal, fans and hardware monitoring

- **Linux:** `drivers/thermal/thermal_core.c`, `drivers/hwmon/hwmon.c`
  (behaviour only), `k10temp.c`, `cros_ec_hwmon.c`, `pwm-fan.c`
  (translate), `coretemp.c`, `drivers/acpi/thermal.c`,
  `fan_core.c`, `drivers/acpi/dptf/`;
  `Documentation/driver-api/thermal/sysfs-api.rst`,
  `Documentation/hwmon/sysfs-interface.rst`.
- **Today:** `Power.ThermalZones` (ACPI zones with passive and
  critical trip points), `Power.Cooling`, ACPI fans, the Framework
  EC's fans and temperatures, the Pi's fan
  (docs/architecture/clock-power-processors.md, "Thermal zones").
- **Framework:** two small classes, as now but open to drivers.
  **Sensors of the machine** (temperature, fan speed, voltage, power:
  Linux's hwmon): any driver publishes readings with labels (the
  processor's own sensors, NVMe, GPUs, the EC, Wi-Fi cards).
  **Thermal zones and cooling devices:** a zone is a temperature with
  trip points; a cooling device is anything with a range of states
  (a fan, the processor's frequency limit, a GPU's power limit, the
  backlight, a charger's current); the binding between them comes
  from ACPI (`_PSL`, `_ALx`) or device-tree maps, and the governor
  (step-wise by default) is the framework's. On both laptops the EC
  runs the fans itself and the system only sets policy (the platform
  profile), which is the right default: the framework must be able
  to *not* control fans. The critical trip point shuts the machine
  down in an orderly way; that path must not depend on any driver
  that can be restarting.
- **Gap:** driver-published sensors (processor, NVMe, GPU);
  cooling-device registration by drivers.

### Processor frequency and idle

- **Linux:** `drivers/cpufreq/cpufreq.c`, `intel_pstate.c` (behaviour
  only), `amd-pstate.c` (translate), `acpi-cpufreq.c`,
  `drivers/acpi/cppc_acpi.c`, `drivers/cpuidle/cpuidle.c`,
  `drivers/idle/intel_idle.c`, `drivers/acpi/processor_idle.c`;
  `Documentation/admin-guide/pm/cpufreq.rst`, `amd-pstate.rst`,
  `intel_pstate.rst`, `cpuidle.rst`.
- **Today:** `Power.PerformanceStates` (CPPC, hardware-managed
  performance states with an energy preference),
  `Power.HardwareFeedback` and `Kernel.ProcessorPerformance` (hybrid
  processors), `Kernel.IdleStates` with ACPI and architecture idle
  states (docs/architecture/clock-power-processors.md,
  docs/architecture/scheduling.md).
- **Framework:** these are not device drivers in the sense of this
  design: they have no device node to stop or restart, they run on
  every processor at raised level, and the scheduler calls them
  directly. They stay **core** code with tables, outside the module
  and recovery machinery. What the framework contributes is inputs:
  the platform profile and the power supply state set the energy
  preference; device **latency constraints** (a sound stream or a
  USB isochronous endpoint asking that wake-up latency stay under a
  bound, Linux's PM QoS) limit how deep idle states may go.
- **Gap:** latency constraints from drivers (main note, "Power
  management"); parity audits of the AMD and Intel paths against
  `amd-pstate.c` and `intel_pstate.c` on the two laptops.

### Suspend, resume and modern standby

- **Linux:** `kernel/power/suspend.c`, `drivers/base/power/main.c`,
  `drivers/acpi/sleep.c`, `drivers/acpi/x86/s2idle.c` (behaviour
  only), `drivers/platform/x86/amd/pmc/pmc.c` (translate),
  `pmc-quirks.c`, `drivers/platform/x86/intel/pmc/core.c` (behaviour
  only); `Documentation/driver-api/pm/devices.rst`,
  `Documentation/admin-guide/pm/sleep-states.rst`,
  `suspend-flows.rst`, `Documentation/power/suspend-and-interrupts.rst`,
  `Documentation/firmware-guide/acpi/lpit.rst`,
  `Documentation/ABI/testing/sysfs-amd-pmc`.
- **Today:** suspend to RAM and suspend to idle with staged power
  handlers (`Io.PowerManagement`), the low-power standby calls
  (`Io.LowPowerStandby`, `Power.StandbyCalls`), AMD's PMC
  (`Drivers.AmdPmc`) (docs/architecture/interrupts-acpi.md, "Suspend
  to RAM", "Suspend to idle").
- **Framework:** the stage numbers become tree order plus dependency
  links (main note, "Power management"), with Linux's phases kept
  because drivers need them: prepare, suspend, late suspend (after
  which the device raises no interrupts except wake ones), "no
  interrupts" suspend, and the mirror on resume. For **modern
  standby** (s0ix: the platform's deepest idle state reached from
  suspend to idle) the framework's part is making sure every device
  is in the state the firmware demands: the low-power idle `_DSM`
  gives a **constraint list** (device, minimum D-state), and after
  suspending devices the framework checks each constraint against the
  node's actual state and reports violators by name. Then, after
  resume, the platform driver's residency counters (AMD's PMC, Intel's
  PMC and the LPIT table's counters) say whether the deep state was
  reached. Both are in Linux (`s2idle.c`'s constraint check and
  `pm_debug_messages`; `amd_pmc`'s `s0i3` statistics) and together
  they turn "the laptop drains overnight" into a named device.
- **Gap:** the constraint check tied to nodes; residency reporting in
  the suspend log; hibernation is **out of scope** in this note (it
  is a memory management feature first).

### IOMMU

- **Linux:** `drivers/iommu/amd/iommu.c`, `drivers/iommu/intel/iommu.c`,
  `drivers/iommu/dma-iommu.c`, `drivers/iommu/iommufd/` (behaviour
  only); `Documentation/arch/x86/iommu.rst`,
  `Documentation/userspace-api/iommufd.rst`,
  `Documentation/core-api/dma-api.rst`, `dma-api-howto.rst`,
  `Documentation/core-api/swiotlb.rst`.
- **Today:** interrupt remapping and DMA remapping on both vendors'
  IOMMUs (docs/architecture/iommu.md): domains (identity, translated,
  blocking), groups from aliases, quirks and ACS, reserved regions
  (RMRR, IVMD, the interrupt window, PCI windows), strict and lazy
  invalidation, faults read on a thread and reported per function,
  fencing into the blocking domain, hot plugged functions always
  translated, `iommu=off|pt|on`. `Io.Dma` gives translated functions
  device addresses of their domain; AHCI, xHCI isochronous streams and
  virtio-gpu map their requests' pages. Graphics (Intel, AMD) gets the
  identity domain: those drivers hand out physical addresses.
- **Framework:** DMA remapping is the base of three things in this
  design: fencing a failed device in recovery, confining user-mode
  drivers' devices, and protecting against hostile devices on
  external ports. What must be written, in the core:
  - page tables for both IOMMUs (and SMMUv3 if an ARM target with
    one appears; the Pi 5 has none usable for this), domains,
    device-to-domain attachment by requester identifier including
    aliases (PCIe-to-PCI bridges, devices that use another function's
    identifier: Linux's alias quirks), command queues and
    invalidation, fault reporting routed to the node;
  - **groups** computed from topology and access control services;
  - reserved regions from firmware (RMRR on Intel, IVMD on AMD: memory
    a device must keep reaching, such as a USB controller's legacy
    emulation area or a GPU's stolen memory) mapped one-to-one, plus
    the interrupt message window;
  - the **DMA service** modes (main note, "The DMA service"): a
    kernel driver's device is in *pass-through* by default (one-to-one
    mapping of all memory, no cost, no protection), in a *translated*
    domain when it is external-facing or the user asks for strict
    mode (`iommu=strict`), and always moved to a *blocking* domain
    when fenced. `AllocateDmaBuffer` and the streaming-map routines
    keep their signatures: in a translated domain `DeviceAddress`
    becomes an address in the domain instead of a translated physical
    address, which is why drivers must already use `DeviceAddress`
    and never `Physical` (to be checked with a build rule);
  - firmware hand-over: Intel's DMAR "opt-in" flag and AMD's
    equivalent say the firmware protected the pre-boot environment;
    the kernel must enable translation before bus mastering is
    turned on for external ports.
- **Power and recovery:** IOMMU state is rebuilt after suspend to RAM
  (both parts, `ResumeInterruptRemapping`).
- **Gap:** the real-hardware default (off until tried on the
  laptops), the GPU drivers' mapping, user-mode DMA grants, ATS and
  PASID, the fault interrupts (polled), AMD's `ivrs_*` overrides; the
  node-owned DMA service of the main note ("The DMA service") is not
  there yet: drivers still pass `TDmaAttributes`.

### NFC, fingerprint readers, smart cards

- **Linux:** NFC: `net/nfc/core.c` (translate),
  `drivers/nfc/nxp-nci/i2c.c` (behaviour only),
  `Documentation/networking/nfc.rst`,
  `Documentation/driver-api/nfc/`. Fingerprint readers and smart card
  readers have no kernel drivers: libfprint and pcsc-lite with the
  CCID driver talk USB (and SPI, for some readers) from user space.
- **Today:** none.
- **Framework:** all three are user-mode drivers with user-mode
  services (user-mode note). NFC controllers are I2C devices speaking
  NCI; the driver host holds an I2C grant and the service speaks NCI
  to it. Fingerprint: a `fingerprint` service (enrol, verify,
  identify, list and delete templates, with templates stored
  per user and never leaving the service) used by the login screen
  and the lock screen; readers that match on the chip keep templates
  themselves. Smart cards: a service with the PC/SC interface, which
  is what ported software expects.
- **Power and recovery:** readers are powered only while a client
  waits for a finger or a card (USB selective suspend with remote
  wake where the reader supports presence detection). A driver
  restart cancels the operation in progress; the service reports
  "try again".
- **Gap:** all of it; the Framework 16's fingerprint reader is the
  one present on a target. NFC: none of the targets; lowest priority.

### Keyboard backlight and RGB lighting

- **Linux:** `drivers/leds/led-class.c`, `led-class-multicolor.c`
  (behaviour only), `drivers/leds/leds-cros_ec.c`,
  `drivers/platform/chrome/cros_kbd_led_backlight.c` (translate),
  HID lighting drivers (`drivers/hid/hid-lg-g15.c`, `hid-asus.c`,
  `hid-steelseries.c`; translate), and user space (OpenRGB) for most
  RGB hardware; `Documentation/leds/leds-class.rst`,
  `leds-class-multicolor.rst`,
  `Documentation/ABI/testing/sysfs-class-led`.
- **Today:** `Io.KeyboardBacklight` with the Framework's QMK/VIA
  keyboards (`Drivers.QmkKeyboardBacklight`, `Drivers.QmkVia`) and the
  EC's backlight; keyboard indicator lights
  (`Drivers.UsbKeyboardLights`).
- **Framework:** a **lights** class: a light has a function name
  (keyboard backlight, a keyboard's per-key or per-zone lighting,
  caps lock, a power or charging indicator, a light bar, a privacy
  LED), a brightness range, optionally colour (RGB per light, or a
  zone map with a count and layout for per-key devices), and
  optionally hardware effects by name. The class remembers what was
  set and replays it after resume and after a driver restart. HID's
  standard lighting usage page (LampArray) gives a generic driver for
  devices that implement it; the rest are vendor drivers, in user
  mode. The MSI's SteelSeries per-key keyboard is a USB HID device
  driven this way.
- **Power and recovery:** lights go off with the display by policy
  and at suspend; restored on resume by the class.
- **User space sees:** `/dev/lights` (list, get, set), behind the
  settings pages and for programs that want effects.
- **Gap:** the class generalising today's keyboard backlight path;
  the MSI's keyboard.

### Firmware update

- **Linux:** `drivers/firmware/efi/capsule-loader.c`,
  `drivers/base/firmware_loader/sysfs_upload.c` (behaviour only),
  `drivers/firmware/efi/esrt.c` (translate),
  `drivers/thunderbolt/nvm.c`, `drivers/nvme/host/ioctl.c` (firmware
  download and commit through pass-through), and in user space fwupd
  with the Linux Vendor Firmware Service;
  `Documentation/ABI/testing/sysfs-firmware-efi-esrt`,
  `Documentation/driver-api/firmware/fw_upload.rst`.
- **Today:** none. (Loading firmware *into* devices at start is the
  firmware service and exists: `Io.Firmware`.)
- **Framework:** three paths, all driven by one user-mode updater:
  1. **UEFI capsules** for system firmware and anything the firmware
     can flash itself (the usual path for laptop firmware; the Framework's
     updates are published this way). The
     kernel exposes the ESRT (which firmware components exist, their
     versions, the last attempt's status; read from the UEFI
     configuration table at boot) and the updater stages a capsule
     either through the `UpdateCapsule` runtime service
     (`Firmware.UefiRuntime` already wraps runtime services) or, more
     robustly, as a file on the ESP with the `OsIndications` variable
     set, which the firmware processes at the next boot.
  2. **Device update protocols** from user mode over grants or
     pass-through: NVMe firmware download and commit, USB DFU, HID
     vendor protocols (docks, keyboards, receivers), Thunderbolt and
     USB4 router and retimer NVM, the ChromeOS EC's flash commands.
     Each is a plugin of the updater, as in fwupd.
  3. **Driver-assisted upload** for devices only their kernel driver
     can flash: the driver registers an upload target (prepare,
     write, poll, cancel), and the updater writes the image to it.
  Safety rules in the updater: mains power or battery above a
  threshold, no suspend during a flash (a power hold), the device's
  driver told to stand aside (the node is put in an "updating" state:
  no runtime suspend, no recovery ladder), versions and signatures
  checked against the metadata before anything is written.
- **User space sees:** `firmware list/update`, a Control Panel page,
  and the device event stream for progress.
- **Gap:** all of it. Whether to consume LVFS metadata and cabinet
  files directly (they are public; Framework publishes
  there, and whether MSI does for this machine is to be checked) is an open question in the main note.

### Hardware errors

Covered in the [recovery part](driver-framework-recovery.md) ("Hardware error records"). Sources: machine
checks (the exception stub exists; decoding the banks and surviving
corrected errors does not), PCIe AER and DPC (above), ACPI's
firmware-first errors (the HEST, BERT and generic error source tables;
Linux's `drivers/acpi/apei/ghes.c`), IOMMU faults, NVMe and SATA health
warnings, memory errors reported by the firmware. Linux references:
`arch/x86/kernel/cpu/mce/core.c`, `Documentation/admin-guide/RAS/`,
`Documentation/firmware-guide/acpi/apei/`.

## virtio and other guest devices

- **Linux:** `drivers/virtio/virtio.c`, `virtio_input.c` (behaviour
  only), `virtio_pci_modern.c`, `virtio_ring.c`, `virtio_balloon.c`
  (translate), `drivers/block/virtio_blk.c` (behaviour only),
  `drivers/net/virtio_net.c`, `drivers/char/virtio_console.c`,
  `drivers/char/hw_random/virtio-rng.c`, `sound/virtio/` (translate),
  `drivers/gpu/drm/virtio/` (MIT), `fs/fuse/virtio_fs.c`;
  `Documentation/driver-api/virtio/virtio.rst`. The virtio
  specification itself (OASIS) is the primary reference and is freely
  usable.
- **Today:** `Drivers.VirtioPci` (the modern PCI transport),
  `Drivers.VirtioBlock`, `Drivers.VirtioNet`, `Drivers.VirtioGpu*`,
  `Drivers.VirtioUsedRing`. No MMIO transport (so QEMU's ARM `virt`
  machine lists its virtio-mmio devices without driving them,
  docs/architecture/aarch64.md), no rng, input, console, balloon,
  sound or file system.
- **Framework:** virtio is a bus with two transport drivers (PCI,
  MMIO); each creates a virtio device node with identifier
  `virtio:dDDDDvVVVV`, and device drivers bind to those and never see
  the transport. Queues, feature negotiation and the reset and status
  dance are the bus's. Since QEMU is where every framework feature
  is tested first, the missing device types matter more than their
  consumer relevance suggests:

  | Device | Tests it enables |
  |---|---|
  | virtio-rng | the entropy source registration; the first user-mode PCI driver (phase U5) |
  | virtio-input (keyboard, mouse, tablet, multi-touch) | the input class's capabilities, touchscreen and pen events with no hardware; a user-mode input driver |
  | virtio-console | a second serial path; a host channel for test control |
  | virtio-sound | jack events, several streams, capture, with no real codec |
  | virtio-balloon | memory pressure tests driven from the host |
  | virtio-fs or 9p | sharing a host directory, which would speed up the test loop (no disk image rebuild) |
  | virtio-mmio transport | the device-tree path on ARM `virt` |
  | virtio-iommu | DMA remapping tests on ARM `virt` |

- **Power and recovery:** virtio's reset is cheap and complete, so
  these are the reference devices for the recovery tests in the main
  note. QEMU can also inject what real hardware does rarely: PCIe
  AER errors (`pcie_aer_inject_error`), device hot unplug, an NVMe
  device with fault injection, `intel-iommu` and `amd-iommu`.
- **Other hypervisors:** Hyper-V's VMBus devices and VMware's are
  **out of scope**: QEMU/KVM is the test platform, and virtio works
  under others too.
- **Gap:** the virtio bus as a node layer; the MMIO transport; the
  devices in the table, in that order of usefulness.

## Driver gaps by target machine

Drivers (not framework features) that the survey shows are missing,
per target, from the entries above. "Blocks" says what the user loses.

| Machine | Missing | Blocks |
|---|---|---|
| Framework 16 (Ryzen 7040) | fingerprint reader (Goodix, USB) | fingerprint login |
| | SP5100 TCO watchdog | hang recovery by reboot |
| | AMD fTPM (CRB) | disk encryption keys, measured boot |
| | AMD PMF (platform profiles and power sliders), if the EC's own modes are not enough | profile switching parity with Linux |
| | DisplayPort and HDMI audio on the Radeon GPUs | sound over the monitor cable |
| | AMD sensor fusion hub (if the machine's sensors are behind it) | ambient light and accelerometer by that path; to be checked on the machine |
| | SMBus controller (PIIX4-compatible) | memory module data, some sensors |
| MSI Raider GE76 (Alder Lake) | NVIDIA RTX 3060 | discrete rendering; external displays wired to it (the HDMI and mini-DisplayPort outputs on this class of machine usually are: to be checked) |
| | UCSI | USB-C port state and Power Delivery information |
| | MSI EC and WMI | fan modes, battery thresholds, function-key switches |
| | SteelSeries per-key keyboard lighting | keyboard RGB |
| | Intel TCO watchdog, Intel PTT (CRB) | as above |
| | Intel PMC (residency counters) | diagnosing standby drain |
| | Realtek card reader, if fitted | SD cards |
| | HDMI and DisplayPort audio on the Intel GPU | sound over the monitor cable |
| | I801 SMBus | memory module data |
| Raspberry Pi 5 | Broadcom Wi-Fi (brcmfmac over SDIO) and Bluetooth (UART) | all wireless |
| | VC4 display and V3D | accelerated graphics, mode setting beyond the firmware's |
| | DWC2 (the USB-C port as host or device) | minor |
| | camera and display connectors (CSI/DSI through RP1) | optional hardware |
| QEMU | EHCI; virtio-mmio; the virtio devices listed above | test coverage |
| Common hardware beyond the targets | Intel I225/I226 Ethernet; Qualcomm Wi-Fi; USB Ethernet docks; USB audio class 2; UAS; printers; USB serial | everyday peripherals |

Items marked "to be checked on the machine" are assumptions from the
class of hardware, not from reading that machine; the automated driver
audit of the main note ("every node with its driver, and every node
without one") replaces them with facts once device nodes exist.

## Out of scope, in one place

| Not planned | Reason |
|---|---|
| SR-IOV | the system is not a hypervisor |
| OHCI and UHCI host controllers | USB 1.1 devices work through hubs' transaction translators on xHCI and EHCI |
| Firmware-managed Thunderbolt (ICM) | both targets use the software connection manager |
| Thunderbolt networking between hosts | niche |
| Smart battery subsystem, port multipliers, legacy IDE, floppy, parallel ports | obsolete hardware |
| PS/2 touchpad protocols (Synaptics, ALPS, Elan) | modern laptops use I2C-HID; revisit if a target has one |
| UFS | no target has it |
| Zoned block devices, self-encrypting drives, inline encryption | server or niche features |
| WWAN modems | no target has one; the class shape is recorded |
| MIPI camera pipelines | no laptop target needs one; mechanisms are designed in |
| Crypto engine drivers | processor instructions are faster on this hardware |
| Wake on wireless and wake on Bluetooth | later, after ordinary wake sources |
| Firmware attributes (BIOS settings from the system) | later |
| Hyper-V and VMware guest devices | QEMU/KVM is the test platform |
| Full common-clock, regulator and pin-mux frameworks | the Pi 5 needs little; a provider registry covers it |
| Hibernation | a memory management project first |
| InfiniBand, Fibre Channel, SAS, server management controllers (IPMI), EDAC memory controllers, NVDIMM | not consumer hardware |
