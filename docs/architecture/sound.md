# Sound

<!-- summary: Audio drivers, HDMI audio, voice engine, effects, sound programs -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Sound

The audio framework (`Io.AudioOutput`, `Io.AudioStreams`) is the part of
sound that does not depend on the hardware:
- **Outputs.** A sound driver registers each output with routines to
  start and stop playing, report where the hardware is in the ring, and
  set the volume. The output gets a ring of 16 page-sized periods, played
  as 16-bit stereo at 48 kHz, and a device file of its own: `/dev/audio0`
  for the first, then `/dev/audio1`... (`/dev/audio` is the default
  output's alias, below). Hardware without a volume control (HDMI,
  Bluetooth) gives no volume routine and the mixer scales the samples by
  the master volume, on the same curve as the drivers' amplifiers (below,
  "The volume curve"). A driver that plays its own copy of the ring
  or must clean it out of the caches gives `PeriodWritten`, called after
  each period is mixed with its number since the start.
- **Streams.** Every open of the device is a stream of its own, so any
  number of programs play at once. A stream's format is 8, 16, 24 or
  32-bit integer or 32-bit float samples, 1 to 8 channels (WAVE order)
  and 8 to 192 kHz (`ControlAudioSetFormat`). Its samples wait in a 64 KiB
  queue; a write waits while the queue is full. Mono goes to both
  sides at full level.
- **Mixing.** The mixer thread (`RunAudioMixer`) keeps four periods ahead
  of the hardware. For each it takes every stream's next frames: it
  folds other channel counts into stereo (centre and surround at 1/√2,
  LFE left out), converts the rate (below, "Rate conversion"), applies
  the stream's volume, sums the streams (no division by their number)
  and clips to 16 bits. A 16-bit stream at 48 kHz and 100% comes out
  bit for bit. All of it is
  integer arithmetic; float samples are decoded from their bits. The
  hardware starts when a stream has data and stops after half a second of
  silence; each period it finishes (the driver calls
  `AudioPeriodsElapsed`) wakes the mixer.
- **Draining and controls.** Draining (on request, and on close) waits
  until the stream's last sound has been played. A stream has its own
  volume; the master volume (the hardware's) applies to all. The queue's
  fill and the frames mixed so far can be asked for.

**Rate conversion** (`Io.AudioResampler`). Band-limited interpolation
(J. O. Smith's method, the family speex's and PipeWire's resamplers
belong to): each output frame is the sum of the input frames within 24
of it on either side, weighted by a Kaiser-windowed sinc (beta 7) cut at
92% of the input's Nyquist frequency, read from a table of 256 points an
input sample (`Io.AudioResamplerTable.inc`, written by
`scripts/make-audio-resampler-table.py`: the kernel uses no floating
point) with linear interpolation between them. Lowering the rate, the
filter is stretched to the output's Nyquist frequency (more frames, each
weighted less), so nothing above it folds back. Equal rates skip the
filter: the frames pass unchanged. A stream that runs dry is given
silence until its filter's tail is out (24 input frames), so its last
sound is not held back; data after that starts afresh. Capture streams
use the same converter. Measured by `make audio-resampler-test` (0 dBFS
tones into 48 kHz):

| from | 1 kHz | 8 kHz | 15 kHz | 18 kHz | before (linear interpolation) |
|---|---|---|---|---|---|
| 44.1 kHz | 0.0 dB | 0.0 dB | 0.0 dB | 0.0 dB | 0.0, -0.95, -3.4, -5.1 dB |
| 22.05 kHz | 0.0 dB | 0.0 dB | - | - | 8 kHz -3.9 dB |
| 96 kHz | 0.0 dB | 0.0 dB | 0.0 dB | 0.0 dB | 30 kHz folded to 18 kHz unattenuated |

The image of 21 kHz at 44.1 kHz (at 23.1 kHz) is -63 dB, 30 kHz at
96 kHz folded to 18 kHz -100 dB. The cost is 48 multiply-adds a channel
an output frame (more when lowering the rate: 192 kHz takes 192).

**The volume curve** (`Io.AudioVolume`). A volume in percent means the
same on every output: as PulseAudio and PipeWire map their sliders, the
amplitude is the cube of the fraction, so 100% is 0 dB (unity), 80%
-5.8 dB, 50% -18 dB, 10% -60 dB. The HD Audio driver turns that into its
output converter's amplifier steps from the amplifier's capabilities
(the 0 dB step, the step size; the function group's when the converter
has none): 100% is the 0 dB step, never the gain above it; AC'97 into
its 1.5 dB attenuation steps, USB audio into its 1/256 dB volume, and
the mixer scales by the amplitude where there is no hardware volume.
Before, each driver spread the percent linearly over its steps (80% was
-13.5 dB on a codec with 64 dB of range, -9 dB on AC'97) and the mixer
used the square. Every output starts at 100% (the system settings
service gives the volume people chose). The HD Audio line in the log
gives the amplifier's steps (`volume 88 steps of 75 mB, 0 dB at 87`).

Recording (`Io.AudioInput`, `Io.CaptureStreams`) mirrors playing:
- **Inputs.** A driver registers each input with routines to start and
  stop capturing, report where the hardware is in its ring and set the
  gain. The input gets a ring like an output's and a device file: the
  first input is `/dev/audioin`.
- **Capture streams.** Every open is a capture stream with its own
  format, any of those streams take, and its own volume. The hardware
  captures while any stream is open. As periods fill, the capture thread
  (`RunAudioCapture`) hands each one to every stream. The stream converts
  the rate, spreads stereo over its channels (mono gets the average) and
  queues the result. Its samples wait in a 64 KiB queue until read; what
  doesn't fit is dropped and counted (`ControlAudioGetDropped`). A read
  waits for at least one frame.
- **Monitors.** Each output also has a monitor input
  (`/dev/audiomonitorN` for `/dev/audioN`). It has no hardware: the mixer
  feeds it every period it mixes, so what plays can be recorded. Like
  loopback capture elsewhere, it only delivers while the output plays.
  `/dev/audiomonitor` records what `/dev/audio` plays: the mixer feeds it
  the periods of whichever output that is now.
- **Input names by a rule.** Inputs are numbered by kind, not by who
  registered first, since a driver may be a module loaded later: an
  HD Audio codec's inputs first, then digital microphones (AMD's ACP
  PDM), then a headset (Bluetooth hands-free); among one kind, in the
  order they came. An input that arrives ahead of others in that order
  renames them (`[sound] /dev/audioin is /dev/audioin1 now`), as udev
  names by rules. There is still no default input setting: an alias
  like `/dev/audio`'s would need one.

The Intel HD Audio driver (`hd-audio`, `Drivers.HdAudio`) resets the
controller, finds its codecs and makes each a function sub-node
(`codecN`, device-nodes.md, "Composites and sub-nodes") with Linux's
codec ids; it is their bus (`Drivers.HdAudio.Bus`: the immediate command
interface, streams opened per output and input, stream tags counted per
direction). The codec drivers (`Drivers.HdAudio.CodecDriver`:
`hda-codec-realtek` with Linux's fix-ups for the Framework and MSI
boards, `Drivers.HdAudio.Fixups`, and `hda-codec-generic`) look in the
codec's audio function group for its analog output pins and an input
path (a connected input pin feeding an input converter), directly or
through one mixer or selector (`Drivers.HdAudio.Codecs`), power them
up, enable the pins and unmute them, and register an output and an
input for the codec. The output plays on every analog output pin, as
Linux's generic parser sets them up (`Drivers.HdAudio.Automute`: line
outs, speakers, then headphones, each later pin on a converter of its
own where it can, all on the one stream), and the speakers (and line
outs) are muted by pin control while headphones are plugged in
(Linux's automute: speakers when a headphone jack detects presence,
line outs too when there are speakers; the EAPD amplifier off with
them). The input follows the jacks (`Drivers.HdAudio.InputChoice`,
Linux's auto-mic): the external microphone when it is plugged in, else
the internal one; a headset microphone without detection of its own
(sequence Ch) follows the headphone jack. Codecs of Realtek's ALC225
family (0215, 0225, 0285, 0289, 0295, 0299) with a headset fix-up (the
Framework 16's ALC295 through Linux's `ALC269_FIXUP_HEADSET_MODE_NO_HP_MIC`)
switch the combo jack's mode as Linux's `alc_update_headset_mode` does
(`Drivers.HdAudio.HeadsetMode`): unplugged, headphones, or a headset
whose plug type (CTIA or OMTP) is found by the coefficients'
measurement, the coefficient tables of `alc_headset_mode_*` written to
nodes 20h and 57h, the headphone pin muted around each switch. The jack
thread drives all three in Linux's order (input, headset mode,
automute). Before its paths, a Realtek codec gets Linux's start-up
(`Drivers.HdAudio.RealtekInit`, at start and after a resume):
`alc_fill_eapd_coef`'s coefficient that hands the EAPD amplifier
lines to the verb (ALC295: 67h's top nibble 3, 36h bit 13 and 10h
bit 9 cleared), the ALC225 family's headphone depop calibration
(`alc285_hp_init`, coefficients 58h, up to a second) with a plugged
headphone powered up low then high (`alc225_init`), and EAPD on for
pins 0Fh, 10h, 14h, 15h and 17h that have the line
(`alc_auto_setup_eapd`). Each stream is a
buffer descriptor list with an entry per period, each interrupting when
done (by MSI; otherwise a timer polls the positions;
`Drivers.HdAudio.Streams`). The output's volume and the input's gain
are their converters' amplifiers. The codec's jacks are its node's
properties (`Drivers.HdAudio.Jacks`, `.JackWatch`), polled once a
second. HDMI and DisplayPort codecs (Intel, AMD, NVIDIA) are
`hda-codec-hdmi`'s (`Drivers.HdAudio.HdmiCodec`, `.HdmiPorts`): their
digital pins and converters, Intel's pin to port maps (AMD's port n is
pin 3 + 2n), and the `display-audio` composite with the GPU's display
node.

**HDMI and DisplayPort audio** needs both sides, as Linux's audio
component splits it. The display driver registers a provider
(`Graphics.DisplayAudio`): its audio ports (the codec's port number,
the KMS connector, DisplayPort or HDMI, whether a monitor is there and
its ELD, made from its EDID by `Graphics.Eld`), power up, a port's
audio on (with the rate) and off, and a poll. `display-audio` starts
with the provider and its power up; the pins' jacks then follow the
provider's ports, not the pins' sense (the jack thread polls the
provider each second, so plugging a monitor in or out is a jack event
and brings its output or takes it away). A pin whose port has a monitor
with audio gets an output: the port's audio turned on at the display
first, then the stream prepared as Linux's HDMI codec prepares a PCM
(`Drivers.HdAudio.HdmiStream`): what the ELD lets the monitor take
(32-48 kHz 16-bit stereo always), the pin's amplifier, the stereo
channel slots (AMD's multichannel verbs, paired before revision 3), the
audio infoframe rewritten only when what the pin sends differs (AMD:
the channel allocation verb), AMD's ramp rate, Intel's coding type,
the stream.

- **Intel** (`Drivers.IntelAudio`, `Drivers.IntelAudioPorts`; i915's
  `intel_audio.c` for display versions 12 and 13): a port per pipe the
  driver runs with HDMI or DisplayPort SST (not eDP), numbered by its
  DDI port; the EDID's base block and CTA extension over AUX or GMBUS.
  Power up requests the audio playback power well (PW_3 on Tiger Lake,
  PW_2 on Alder Lake), checks that CDCLK is at least 192 MHz (changing
  it is not written) and restores AUD_FREQ_CNTRL and the pin buffer.
  Enable: DisplayPort's early hblank (AUD_CONFIG_BE), the transcoder's
  audio output, a vblank, the hardware ELD invalidated (the ELD goes
  over the provider, as over Linux's component, not the ELD buffer),
  then AUD_CFG (DisplayPort: Maud/Naud by the hardware; HDMI: the
  pixel clock's setting and Linux's N table). Disable is i915's too.
  Hotplug is the port's live state (SDEISR for the combo ports, the
  display engine's HPD ISR and SDEISR for Type-C; Tiger Lake's Linux
  reads the FIA's live state instead), when the firmware armed it.
- **AMD** (`AmdGpu.Audio`, `AmdGpu.AudioPorts`; DC's `dce_audio.c`,
  the DCN 3.x stream encoder and AFMT): every DCN the driver knows,
  3.0.0, 3.0.2, 3.0.3, 3.1.4, 3.2.0, 3.2.1 and 4.0.1, each with its
  registers from `AmdGpu.DisplayIoRegisters` (the resource pools' AUX,
  DIG and audio counts; DCN 4.1's back end mode and clock in
  DIG_BE_CLK_CNTL, which `dcn401_is_dig_enabled` also wants on; the
  two-bit DTO select of DCN 3.0 and 4.1; only DCN 3.1.4's AFMT has the
  memory power routines, the others' setup clears the forced power-off)
  and its DisplayPort reference clock (DCN 3.0 730 MHz and 3.1.4
  600 MHz as their clock managers start; DCN 3.2, 3.2.1 and 4.0.1 the
  boot snapshot, DFS slice 2's divider over the DENTIST VCO, 716.666
  and 720 MHz when unreadable; the VBIOS's spread spectrum adjustment
  is not made). A port per taken-over pipe
  whose DIG runs DisplayPort SST or HDMI (not the eDP panel); its
  azalia endpoint and codec port are the DIG's number. DisplayPort's
  EDID comes over the sink's AUX engine; HDMI's over the DDC line the
  video BIOS gives the connector whose encoder is the DIG back end's
  transmitter (`AmdGpu.DisplayObjects`: the display object table, its
  I2C record, the GPIO pin table) through DC's hardware I2C engine
  (`AmdGpu.DdcEngine`, `dce_i2c_hw.c` with `hw_ddc.c`'s pad setup).
  Power up is the endpoints' hardware init; enable writes, for HDMI,
  the audio InfoFrame's line and AVMUTE, the AFMT's audio clock and
  60958 channel status, the audio delay and the ACR (N and CTS for
  32, 44.1 and 48 kHz from `get_audio_clock_info`'s tables by the
  pixel clock and HDMI_CONTROL's deep colour; a 4:2:0 mode's halving is
  not made); then the endpoint's sink information from the ELD
  (speakers, formats and rates, HBR, ids, name), DTO0 from the timing
  generator (HDMI) or DTO1 from the DP reference clock, the endpoint's
  enable, then for DisplayPort the DIG's audio clock, Naud, timestamps,
  60958 status and secondary packets, and the samples; disable undoes
  them in DC's order. Hotplug is the DIG's HPD pin, or when it has none
  the sink answering on AUX (DisplayPort) or the EDID's first block on
  DDC (HDMI).

`make hda-codec-test` checks the codec logic on modelled codecs (the
automute, input choice, headset coefficients and HDMI stream verbs
against Linux's); `make display-audio-test` the Intel and AMD register
writes against i915's and DC's sequences; `make hdaudio-codecs-qemu-test`
the sub-nodes in QEMU.

The AC'97 driver (`Drivers.Ac97`) drives Intel ICH-style controllers:
the codec's mixer and the bus master are I/O ports, and the PCM out box
plays a list of 32 buffer descriptors that describes the ring twice
over. The box stops at its last valid entry, so the driver keeps moving
that entry to just before the current one. Descriptors take 32-bit
addresses, so the ring comes from `AllocateZeroedPhysicalPageBelow`.
It signals on its PCI interrupt line as each buffer completes; the
handler clears the box's status (the line is level triggered and may be
shared). Without routing tables, a 10 ms timer follows the box instead.

The USB audio driver (`Drivers.UsbAudio`) takes audio class 1, 2 and 3
devices as Linux 7.3.7's snd-usb-audio does. It is offered the audio
control interface. `Drivers.UsbAudioFunction` reads the function: the
control interface's protocol (unknown ones are taken as UAC1, Roland's
vendor interfaces too), its streaming interfaces (UAC1's
`baInterfaceNr`, UAC2/3's interface association, NuForce's at the next
interface), a UAC3 BADD profile from the association's subclass, and
each streaming setting's format (format type I and III; type II is not
PCM and is skipped), its rates (UAC1's table or range with the C-Media
and Creative fixes; UAC2/3's `GET_RANGE` on the clock source with the
Presonus, Focusrite and Line6 filters and `VALIDATE_RATES`), its
channel map, its endpoint attributes and its sync endpoint (explicit
feedback, implicit feedback by implicit.c's tables and rules). The
clock source behind a terminal is found through selectors and
multipliers with clock.c's validity checks, automatic selection and
quirks, and rates are set on the clock source (UAC2/3) or the endpoint
(UAC1). `Drivers.UsbAudioQuirks` holds quirks.c's `quirk_flags_table`
(generated by `scripts/make-usb-audio-quirk-table.py` from the Linux
source) and the device quirks of stream.c, format.c and quirks.c.

The driver chooses one playback and one capture setting (48 kHz first,
then two channels, then 16 bits before 24, 32 and float; Linux leaves
that to the program) and registers an output and an input (a headset's
rank). Starting a stream prepares it in snd_usb_endpoint_prepare's
order (alternate 0; the setting first for UAC1 and `SET_IFACE_FIRST`;
the pitch; the rate; the setting last for UAC2/3), powers a UAC3 power
domain up, and opens the endpoints. Playback's packets are copied from
the output's ring into packet buffers of the device's channels and
sample format (and rate, through `Io.AudioResampler`, for a device
without 48 kHz); `Drivers.UsbAudioEndpoints` decides each packet's
frames as endpoint.c does: the nominal rate's remainder, the rate an
explicit feedback endpoint reports (10.14 or 16.16, its shift found,
the Tenor quirk), or the frames of the capture packets for implicit
feedback. Capture's packets are converted into the input's ring as
they arrive. How many packets are queued and how often they interrupt
follows data_ep_set_params' URB sizing (at most 18 ms queued, an
interrupt an URB). Stopping closes the endpoints (only the stream's own:
`UsbStopIsochronousEndpoint`, so a webcam's microphone and its video go
on independently) and puts the interface back on alternate 0.
`Drivers.UsbAudioMixer` finds the feature unit on the playback path
(USB streaming to a speaker) and the capture path (a microphone to USB
streaming), reads its range as get_min_max_with_quirks does (the
resolution checks, volume_control_quirks, the dB sanity rules) and
gives the output's volume and the input's gain; a BADD function uses
its fixed units 2 and 5. `make usb-audio-test` runs these units against
model UAC1, UAC2 and UAC3 devices.
Isochronous transfers are a stream in the xHCI driver
(`Drivers.XhciIsochronous`): the class driver supplies packets and
hears when each has gone. Details, the comparison with Linux and what
is left: [driver-framework-usb-class-drivers.md](driver-framework-usb-class-drivers.md),
"USB audio class 2 and 3".
Built-in sound starts before the USB controllers, so it keeps the first
device names.

### Registering and its lock

Sound registers from more than one thread. The HD Audio codecs, ACP's
microphones, HDMI ports, AC'97 and USB audio register their outputs and
inputs from their drivers' starts, which hold the device manager's
binding lock; a Bluetooth headset's output (`Bluetooth.Audio`) and its
hands-free input (`Bluetooth.HandsFree`) register from Bluetooth's
thread, which does not hold it. Two registrations at once used to read
the same count, take the same number, place and name, or move the
inputs' names along a table the other was shifting.

**One lock, as Linux's `sound_mutex`.** Linux's sound core
(`sound/core/sound.c`) keeps the minor table `snd_minors[]` under one
mutex: `snd_register_device` finds the free minor, adds the device
(`device_add`, the driver core's own locks inside it) and fills the
table under it, and `snd_open` looks its minor up under it. Its other
lock, `snd_card_mutex` (`init.c`), guards the card slots; here there are
no cards (a driver registers its outputs and inputs straight away), so
there is no counterpart, and `snd_device_register`'s per-card list is
the driver's own. One lock covers outputs and inputs, as `sound_mutex`
covers every kind of minor: an output's registration makes its monitor
inputs in the inputs' table. The lock is `Io.AudioOutput`'s
registration lock (`AcquireAudioRegistration`, a recursive kernel
mutex), set up at start-up right after the I/O manager, before any
driver starts. Under it:

- `RegisterAudioOutput`: a gone output's place taken again, or a new
  output with its `/dev/audioN` and monitor, and for the first one
  `/dev/audio`, `/dev/audiomonitor`, the `audio` driver object, the
  mixer's event and the placement lock (two first registrations once
  made two of each);
- `UnregisterAudioOutput`;
- `RegisterAudioInput`: an input of the same node taken back, or a
  place by rank, the moves and the new `/dev/audioinN` (and the
  `audioin` driver object the first time);
- `DetachAudioInput` and the monitors' registrations.

**The order**, outer first:

1. the device manager's binding lock (held by a driver's start or stop;
   Bluetooth's thread registers without it);
2. the registration lock;
3. the placement lock (outputs), then an output's or an input's streams
   lock;
4. the device table's spin lock and the object namespace's lock
   (`CreateDevice`, `RenameDevice`, `UnlistDevice`).

Nothing under the registration lock takes the binding lock (no
registration asks for a module or binds a driver; `RequestModule`
refuses under the binding lock anyway). The mixer and the capture
thread never take it: they read the tables without it, so neither
waits for a registration nor a registration for them. An entry is
never taken out of a table (a gone output keeps its place), and a count
is published as Linux's `smp_store_release` / `smp_load_acquire` pair
does it: the registration writes the entry and its records, then stores
the count with release (`AtomicStore`: `stlr` on arm64, a plain store
on x86-64); every reader loads it with acquire (`AtomicLoad`: `ldar`,
a plain load), so a reader that sees the count sees the entry. Without
that the Pi 5's cores could see the count before the entry. What the
registration writes after publishing (an input's ring and routines) is
read only under the input's streams lock, and only once a reader opened
it. Under it only the
registering driver's own routines are called (its volume, its gain, an
input taken back starting again for its readers), so a driver must not
wait there for another thread that registers sound; Bluetooth's thread
registers its own outputs and inputs and calls its own routines.

**Renames and open files.** The inputs that move along for a new one
(`MoveInputsOn`, the last first, each to the name the one after it
freed) are renamed under the registration lock; `RenameDevice` changes
the device's name in the device table under the table's spin lock and
its link in `\Device`. An open file holds the device object, not its
name, so a reader of `/dev/audioin1` goes on reading the same input
once it is `/dev/audioin2`. An open by name that races a move finds
whichever input has the name at that moment (Linux's minors do not
move, so this does not arise there). `CreateDevice` lists a new file
before the registration gives it its output or input; an open takes the
registration lock to read that (`OpenAudioDevice`, `OpenInputDevice`),
so one in between waits for the registration to finish, as `snd_open`
waits on `sound_mutex` for `snd_register_device` to fill the minor. It
lets the lock go before its placement and streams locks, so an open
never holds it while the driver starts its hardware.

`make audio-registration-qemu-test` boots a machine without sound with
the `audioregistrationtest` option (`Kernel.AudioRegistrationTest`):
three threads, released together on both processors, register a codec's
input, a headset's and an output, three rounds; afterwards
`/dev/audioin` to `audioin5` are the codecs' then the headsets' inputs,
each once with its own input, `/dev/audio0` to `audio2` the outputs
each once, every monitor there and no name too many.

### ACP 6.3 digital microphones

A Bluetooth headset's microphone is an input too (registered when a
Bluetooth controller is found, after the built-in ones): recording from
it opens the headset's voice link (hands-free profile, mSBC or CVSD) and
fills it at 48 kHz; see "Voice links and the hands-free audio gateway"
in [bluetooth.md](bluetooth.md).

AMD's Ryzen 7040 laptops (the Framework Laptop 16) wire their
microphones not to the HD Audio codec but to the audio coprocessor's
PDM interface: ACP 6.3, PCI 1022:15E2 revision 63h.
`Drivers.AcpPdm` (`snd-pci-ps` for the coprocessor, `acp-pdm-dma` on
its `pdm-dma` sub-node, as Linux's two drivers) makes them an input of
the framework (`/dev/audioin1`
beside the codec's `/dev/audioin`; `record -d /dev/audioin1 mic.wav 5`).
Its registers come from Linux's `acp63_chip_offset_byte.h` and `acp63.h`
(GPL-2.0-or-later); the sequences follow the behaviour of `pci-ps.c`
and `ps-pdm-dma.c` (GPL-2.0-only, read only). The decisions that need
no hardware are in `Drivers.AcpPdmRules`, which `make acp-audio-test`
checks on the host (QEMU has no ACP).

Taking it, each step logged and nothing more done if it fails:
1. *the function powered*: brought to D0 through its power management
   capability if it was not, memory decoding and bus mastering on, and
   both checked (configuration space answering, D0, memory decoding)
   before a register is read; BAR 0 must reach the scratch memory;
2. *powered on and reset*: the power gating state machine asked to
   power on unless on or already powering on, and waited for (status
   0); `ACP_CONTROL` 1; soft reset asked, acknowledged (both bits),
   released; the ACP's interrupts left off (nothing here uses them);
3. *microphones present*: `ACP_PIN_CONFIG` must have PDM (4, 5, 10, 11
   PDM only; 6, 7, 8, 12, 13, 14 beside SoundWire), and ACPI must have,
   below the ACP's device, a device with `_ADR` 2 whose `_DSD` says
   `"acp-audio-device-type"` 2 (as Linux's `get_acp63_device_config`).
   The ACP's `_WOV`, where there is one, is reported, not required;
4. *the ring*: 16 shared DMA pages (64 KiB, 170 ms), which the ACP
   reads through its address translation: a page table of 16 entries in
   its scratch memory (each the page's address, low word, then high
   word with bit 31), group 1 of 4 KiB pages based at 03800000h; the
   ring is the PDM window (04000000h) in the ACP's address space.

Capturing (the framework's Start): the ring programmed again (size,
watermark at half), two channels, decimation 2, the PDM clock on, the
microphone gain field of `ACP_WOV_MISC_CTRL` at Linux's default (3),
the 64-bit byte counter read as the start, PDM and its DMA enabled and
the DMA's enabled bit waited for. Stopping disables the DMA (waits for
it), PDM, and flushes the FIFO.

Nothing interrupts: the capture thread asks for the position every 50
ms, and the driver reads how far the DMA went (the counter's high word,
low, high again until it holds still), converts what is new from 32-bit
to 16-bit stereo with the input's gain (80 percent is unchanged) into
the framework's ring, and gives the position in it. More than the ring
holds since the last look loses the oldest (logged once); a counter
below the last look started again from the ring's start. After suspend
to RAM the ACP is powered on and reset again before the framework
starts capturing again.

What the log shows on the laptop:

    [audio] ACP 6.3 at C5:00.5: pin configuration 4, ACPI device type 2
    [audio] ACP microphones: PDM microphones, 2 channels at 48 kHz (32-bit, captured as 16-bit), polled

or why not (`the pin configuration has no PDM microphones`, `ACPI has
no microphone device (address 2) below it`, `would not power on, power
gating status 0x2`, `soft reset not acknowledged: 0x...`, `the DMA did
not start, its enable register 0x...`).

### HDMI audio (Raspberry Pi 5)

The Pi 5 has no analogue output: HDMI is its only built-in sound.
`Drivers.HdmiAudio` binds the tree's `brcm,bcm2712-hdmi0` and `-hdmi1`
(enabled by `dtoverlay=vc4-kms-v3d-pi5`). Written from Linux's
`vc4_hdmi.c`, untested on the board. When the `vc4` display driver
([vc4.md](vc4.md)) sets a mode on the port, `Graphics.DisplayLinks`
tells it and N, CTS and the audio InfoFrame are set again for the new
link.

**The link stays the firmware's.** The firmware brought HDMI up for its
framebuffer; audio rides on that link, so no mode, PHY or clock is
changed. Per port, in steps that each log (see "What the Pi 5 drivers
log" for the lines):
1. *resources*: the node's register blocks by `reg-names` (`hdmi`, the
   core; `packet`, the packet RAM; `hd`, shared by both ports, with each
   port's MAI and frame counter), and its `dmas` (empty with the
   overlay's `noaudio`: no audio);
2. *clocks*: the HDMI state machine clock (`hdmi`, firmware clock 13)
   from the firmware over the VideoCore mailbox. Linux found that
   reading the controller with it off stalls the processor, so at 0 (no
   display at boot) nothing of the controller is read. The audio clock
   (`audio`: a gate of the DVP over the 108 MHz fixed clock) from the
   tree;
3. *the DVP* (`brcm,brcm2711-dvp`, behind `resets`): the port's reset
   line (held: the firmware did not use the port) and its audio clock
   gate (turned on if off);
4. *hot plug*: HDMI_HOTPLUG bit 0;
5. *the link*: HDMI, not DVI (SCHEDULER_CONTROL bit 0: the firmware read
   the EDID and chose; a DVI sink takes no audio), and the packet RAM on;
6. *the mode*: the TMDS character clock is not a clock the firmware
   names (the PHY's PLL makes it), so `Drivers.HdmiAudio.Link` measures
   it: the whole frame from the timing registers (HORZA/B, VERTA0/B0)
   times the frame rate from the port's frame counter (counter changes
   about 400 ms apart, timed by the generic timer, whose crystal also
   drives the PLL), times 10/8 or 12/8 for deep colour (the general
   control packet). That lands within a few ppm, enough to tell 148.5
   MHz from 148.35 (148.5 / 1.001). A counter that does not move means
   60 Hz is assumed, and logged;
7. *N and CTS* (`Drivers.HdmiAudio.Format`): the HDMI specification's
   table for 25.2, 27, 54, 74.25, 148.5, 297 and 594 MHz and each / 1.001
   (a clock within 300 ppm takes the table's values), otherwise N = 128
   x fs / 1000 and CTS = f x N / (128 x fs); 88.2/96 and 176.4/192 kHz
   take twice and four times N;
8. *DMA*: a 40-bit channel of the controller the `dmas` phandle names
   (`Drivers.Bcm2712Dma`, below), the buffer, and the MAI data register's
   bus address (its physical address: the controller sees the 40-bit
   space as it is);
9. *the MAI and the packets*, as Linux's startup and prepare: MAI reset
   and flush; the sample clock N/M of the audio clock (108 MHz / 48 kHz
   = 2250/1, / 44.1 kHz = 120000/49); MAI_CTL two channels, whole
   samples, aligned, enabled; MAI_FMT PCM at the rate's code; the FIFO
   thresholds (fields moved on the D0 stepping, told from the tree's
   `brcm,bcm2712d0-*` nodes); MAI_CONFIG bit and format reversed with the
   channel mask; the channel map; AUDIO_PACKET_CONFIG (B frame
   identifier 8, zero data on flat and inactive channels, channels 0-1);
   CRP_CFG external CTS with N, CTS_0 and CTS_1; the audio InfoFrame
   (type 84h: two channels, the rest "refer to the stream", speakers
   front left and right) in packet 4 of the packet RAM;
10. *the DMA started* and checked: about 4800 frames must go in 100 ms,
    or the step fails with the channel's and the MAI's registers and no
    output is registered.

Then the port registers an output (kind HDMI, no volume routine). The
EDID is not read (DDC needs an I2C driver the kernel lacks): the
firmware's choice of HDMI over DVI stands for it, and the sink is assumed
to take two-channel PCM, as every HDMI sink with audio does.

**IEC 60958 subframes.** The MAI takes one 32-bit word a sample, ALSA's
`IEC958_SUBFRAME_LE`: bits 0-3 the preamble (8 = Z, a block's first
left sample; 2 = X, left; 4 = Y, right), 4-27 the sample (16-bit samples
in 12-27), 28 validity, 29 user data, 30 the channel status bit, 31 even
parity over 4-30. Frame n of a 192-frame block carries bit n of the
channel status: consumer, linear PCM, copying permitted, original, the
rate, 16-bit words.

**The ring.** So the driver plays its own copy of the mixer's ring: 48
slots of 1024 frames (8 KiB of subframes, one mixer period each), 256
whole blocks, so a slot's place says which frame of a block it starts
with and the DMA going round keeps the blocks' rhythm. The DMA runs round
the slots from start-up, playing silence when nothing plays, so the sink
keeps its audio locked and sounds start at once. When the mixer starts,
its period 0 goes into the slot two ahead of the DMA and period N into
the Nth after it; each period is converted as it is mixed
(`PeriodWritten`) and the slot cleaned out of the caches. A 10 ms timer
follows the DMA's source address: it tells the mixer where it is
(`AudioPeriodsElapsed`) and silences the slots that played, so a mixer
that falls behind leaves silence rather than old sound. The position the
mixer sees stays 0 until the DMA reaches the first slot. The output runs
at the mixer's 48 kHz; 44.1 kHz streams are converted by the mixer, and
the N/CTS, MAI and channel status code take 44.1 kHz (and the others) for
the day the mixer's rate can change.

Kernel options: `hdmiaudio=off` leaves HDMI audio alone; `hdmiaudio=force`
goes on without the firmware's word that the clocks run (no mailbox, or
it says 0), at the risk of a stall the watchdog ends.

**The BCM2712 DMA** (`Drivers.Bcm2712Dma`, written from Linux's
`bcm2835-dma.c`). One controller at `10_0001_0000` appears as two nodes:
`dma@10000`, channels 0-5 (the older kind, not driven), and `dma@10600`,
channels 6-11, the 40-bit "DMA4" kind; each node's
`brcm,dma-channel-mask` says which the operating system may use (6-10).
Channel N's registers are 100h * N from the controller's base. A cyclic
transfer is a ring of 32-byte control blocks (`Drivers.Bcm2712Dma.Blocks`:
TI with the DREQ in bits 9-13, writes paced by it, waiting for write
responses; SRC/SRCI with address bits 32-39, increment, width and burst;
DEST/DESTI the same for the fixed FIFO register; LEN; the next block's
address / 32, so blocks lie below 128 GiB), the last pointing back at the
first. The client's `dmas` cell (41FA000Ah for hdmi0 on C1) gives the
DREQ (bits 0-4), the QoS and panic QoS (16-19, 20-23, straight into CS),
128-bit source reads (bit 24) and bursts of 3 (bit 30). Started with the
first block's address / 32 in CB and CS = active, protection, QoS; stopped
by clearing active, waiting for outstanding transactions and resetting the
channel through DEBUG. No interrupts: the client follows the source
address. Control blocks are shared (uncached); the data is the client's
streaming buffer.

`make hdmi-audio-test` (in `make test`) checks on the host what needs no
hardware: N and CTS against the HDMI table for every clock it lists at
32 to 192 kHz, measured clocks a few ppm off, clocks it does not list;
the MAI's sample rate codes and sample clock fractions; subframe
preambles, parity, channel status bits and blocks across slots; the
InfoFrame, its checksum and packet RAM words; the DMA control blocks and
the Pi 5's HDMI `dmas` cells. The driver itself can only be tried on the
board (QEMU has no BCM2712): see "What the Pi 5 drivers log".

**Volumes, mute and the default output.** Each output's volume (its
hardware's, `ControlAudioSetMasterVolume`) can be muted
(`ControlAudioSetMute`): the mixer then writes silence, whatever the
amplifier can do, and the volume is kept for when it is unmuted (the
monitor input records the silence too: it is what plays). One output is
the default (`ControlAudioGetDefaultOutput`, `...Set`, asked of or set
on any output's file; the first until another is chosen), and the
kernel says what each output is (`ControlAudioGetKind`: HD Audio,
AC'97, USB audio, HDMI, Bluetooth). Anyone may change
these, as anyone at the machine could turn its knobs (the devices are
open to everyone); the system settings service keeps them in the
system's settings (`Sound/N/Volume`, `Sound/N/Muted`,
`Sound/DefaultOutput`) and gives them to the kernel at every boot.

**`/dev/audio`, the default output.** Like a sound server's default
sink, `/dev/audio` is not an output of its own but an alias: a stream
opened there plays on the default output, and follows it. Programs that
name no output open it: libaudio's `OpenAudioOutput('')`, Doom
(doomgeneric), SDL's and OpenAL Soft's "System Audio" (so LWJGL and
Minecraft), RetroArch. A program that names `/dev/audioN` stays on
output N.
- **Moving.** Setting the default wakes the mixer, which at the top of
  its next pass (`FollowDefaultOutput`, before any output mixes) takes
  every stream that follows the default off the other outputs' lists
  and puts it on the new one's. The stream keeps its queue, format,
  volume, pause and rate conversion state; nothing is dropped. The old
  output plays out the periods it had mixed ahead (up to four, 85 ms)
  and stops after its silence; the new one mixes on from the stream's
  next frame, starting at once if it was stopped, so there is no gap.
- **Controls** on a stream of `/dev/audio` act on the output it plays
  on now (volume, mute, kind, latency); `ControlAudioGetOutputNumber`
  says which output that is (N for a stream of `/dev/audioN`).
- **Locks.** A placement lock (a mutex) guards which output's list a
  stream is on and its `Output`; it comes before an output's streams
  lock. The mixer thread takes it to move streams; opening, closing and
  a change of format take it too (so no mixer is in the stream
  meanwhile). Draining follows the stream: it waits on its current
  output's period event and looks again when the stream moves (the mover
  signals every output's event after moving). All of it runs on threads;
  the drivers' interrupts only queue deferred calls, as before.
- **Outputs that come and go.** An output whose device goes (a USB
  headset unplugged, an HD Audio codec or HDMI port whose driver stops
  or is removed, an AC'97 controller's) is unregistered
  (`UnregisterAudioOutput`): its playback stops, its driver's routines
  are not called again, its ring is freed and `/dev/audioN` leaves
  `/dev`. If it was the default, the default moves to the first output
  still there, and the streams that follow the default move with it at
  the mixer's next pass; writes on a stream of `/dev/audioN` itself fail
  (`ErrorNoDevice`). Its place, records and monitor stay, and the next
  output registered takes them again (`audioN` once more; with no gone
  place it is a new number). Bluetooth headphones, whose output is
  always there, are routed by the Bluetooth service, which makes them
  the default while they stream and gives the default back when they
  stop; streams of `/dev/audio` move with it both ways.

In user space, `libaudio` holds `Audio.Device` (format, volume, writing,
draining), `Audio.Outputs` (the outputs there are, their volumes, mutes
and kinds, the default one), `Audio.Wave` (PCM WAV files) and
`Audio.Synthesis` (sine tones from a quarter-sine table and a fixed
point phase).

### The voice engine

`Audio.Engine` mixes voices in a graph, in 32-bit float, the way XAudio2
does:
- **Voices.** A source voice plays the buffers queued on it, in any
  sample kind and rate. Submix voices take what others send them and pass
  it on, in the order of their processing stage. The one mastering voice
  ends the graph. Sound only flows down: to the mastering voice or to a
  submix voice of a later stage.
- **Buffers** (`Audio.Voices`). A buffer plays from its play start to
  its play end, jumping back round its loop region as often as it says
  (or until `ExitLoop`). Callbacks tell when buffers start and end, loops
  come round, the stream ends (the buffer flagged as its end) and passes
  start and end. The rate, times the voice's frequency ratio (its pitch),
  is converted by cubic Hermite interpolation.
- **Shaping.** Every voice has a volume, a volume per channel, a filter
  (`Audio.Filters`: state variable low, band and high-pass and notch, and
  one-pole low and high-pass) and a chain of effects. Each send to a
  destination has an output matrix (how the channels go into the
  destination's) and a filter of its own.
- **Effects** (`Audio.EffectChain`). An effect is a record of routines
  (process in place, parameters, reset, release, the length of its tail)
  and a state, so programs can write their own. A voice stopped with
  `StopPlayTails` keeps processing until its effects' tails have played.
- **Operation sets.** A change made with an operation set waits for
  `CommitChanges` with that set, so several changes land in the same
  pass; set 0 changes at once.
- **Running.** Passes of 10 ms run on the engine's own thread, which
  writes the mastering voice's float samples to `/dev/audio`; the kernel
  mixes them with other programs. Writing waits while the device's queue
  is full, and that paces the engine. Callbacks run on the engine's
  thread and may call back into the engine. An offline engine has no
  device or thread: `RenderAudio` processes passes for its caller, as the
  tests do. `GetPerformanceData` counts voices, passes and frames, and
  the frames queued in the device.
- **Latency.** A full 64 KiB device queue is about 85 ms of float stereo
  at 48 kHz: too late for a game's sound effects. `SetEngineLatency`
  caps how far ahead of the hardware the engine writes (it sleeps 2 ms at
  a time while the device holds more than that), so a voice started now
  is heard within about that much. Games use 40 ms through
  `Audio.EffectPlayer` (docs/architecture/games.md, "Arcade games").

### Effects and 3D audio

The built-in effects implement the effect interface, so they go in any
voice's chain like a program's own:
- **Reverb** (`Audio.Effects.Reverb`): Freeverb's eight comb filters
  (damped feedback: the room's echoes) and four all-pass filters (the
  wash) for each channel, the right a little longer than the left. Room
  size, damping, wet and dry levels and width; its tail lasts until the
  longest comb falls to -60 dB.
- **Echo** (`Audio.Effects.Echo`): a delay line of up to two seconds with
  feedback and a wet/dry mix.
- **Equalizer** (`Audio.Effects.Equalizer`): four peaking bands
  (Bristow-Johnson biquads), each a centre, a gain and a width in
  octaves.
- **Volume meter and limiter** (`Audio.Effects.Dynamics`): the meter
  reports each pass's peak and RMS level per channel; the limiter holds
  the peak under a threshold, its gain dropping at once and recovering
  over the release time, shared by the channels.

`Audio.Spatial` works out what X3DAudio does for an emitter and a
listener (left-handed space: X right, Y up, Z forward):
- **Panning.** Each emitter channel is panned by its direction from the
  listener, with equal power between the two speakers on either side of
  it, over mono, stereo, quad, 5.1 or 7.1 (the LFE gets nothing). The
  channels of a multi-channel emitter sit at their azimuths round it;
  inside its inner radius the sound spreads over every speaker.
- **Distance and cones.** The volume follows a curve of distance (by
  default 1 / distance past the curve's scale), and a cone fades from
  its inner to its outer volume between its angles. Curves also give a
  low-pass coefficient and a reverb send level by distance.
- **Doppler.** The factor comes from the speeds of emitter and listener
  along the line between them, against the speed of sound.
- `ApplySpatial` puts the result on a voice: the output matrix, the
  frequency ratio and the filter.

### The output equalizer

Every output has an equalizer per route (`AudioRouteMain`, speaker,
headphones, line out), run by the mixer on the mixed period before the
software volume (`Io.AudioEqualizer`): up to ten biquads (direct form
I, Q28 coefficients, samples with 12 fraction bits, error feedback),
a preamp (Q24, up to +12 dB) and a limiter linked across the channels
(instant attack, release about 40 ms) that keeps boosts from clipping.
An equalizer that is off is skipped, so Flat is bit for bit what the
mixer made. The HD Audio codec driver tells the output which route
sounds now (from the jacks: headphones when plugged, else the speakers
or line outs) and the codec's identity (vendor, device, subsystem),
and the mixer takes the route's settings when they or the route
change, keeping the filters' history only when the bands stay.

ABI: `ControlAudioGetEqualizer` and `ControlAudioSetEqualizer`
(`TAbiAudioEqualizer`: route, flags (enabled, limiter), band count,
preamp, limiter ceiling, the bands' coefficients), `ControlAudioGetRoute`
and `ControlAudioGetHardwareId`. The kernel takes coefficients, not
frequencies: `Audio.EqualizerDesign` (userland) designs them from
bands (Robert Bristow-Johnson's cookbook: peaking, low and high
shelf, low and high pass), draws the response and reads and writes the
text form, `on -3 limit hp:100:0:0.71 ls:250:5:0.71 ...` (on or off,
preamp in dB, `limit`, then KIND:HZ:DB:Q).

Presets (`Audio.EqualizerPresets`): Flat, Laptop speakers, Framework 16
speakers, Bass boost, Treble boost, Voice and Loudness. Framework 16
speakers is the equalizer of Framework's EasyEffects preset for the
laptop (github.com/FrameworkComputer/linux-docs,
`easy-effects/fw16-easy-effects.json`): a 100 Hz high pass, a +5 dB
low shelf at 250 Hz, +1.5 dB at 2.5 kHz and a +5 dB high shelf at
5 kHz, with a -3 dB preamp and the limiter; its compressor, bass
enhancer and stereo widening are not translated. It is the default for
the Framework 16's speakers (output identity `hdaudio-10ec0295f1110006`,
the speaker route), Flat for anything else.

The system settings service keeps the equalizers
(`SystemRequestSetEqualizer`; any user may set them) by output
identity and route, `Sound/Equalizer/IDENTITY/ROUTE` with `Text` and
`Preset`, and gives them to the outputs at start and to outputs that
appear later (checked every 3 s). The user's own presets are a user
setting list, `Equalizer/Presets`, entries `NAME|TEXT`
(`Configuration.EqualizerPresets`).

The Control Panel's Sound page has the equalizer at its top
(`ControlPanel.SoundEqualizer`): on, the route it applies to (the one
playing now marked), the preset, a graph of the response with a
handle per band (`ControlPanel.EqualizerGraph`: drag for frequency and
gain, the wheel for Q, a double-click adds a band, Delete removes one,
arrows move the chosen one), the band's kind, the preamp and the
limiter, and a name to save the bands as a preset. Changes are heard
at once; Apply keeps them through the service, closing the page
without it puts the old ones back. The taskbar's volume pop-up has an
Equalizer... button that opens the page. The `equalizer` command
lists presets and shows, sets or draws an output's equalizer.

### Programs and tests

The programs are `tone` (plays a tone, or writes it as a WAV file, in
any format), `play` (WAV files: integer, float and extensible, any of the
formats streams take), `record` (records an input into a WAV file),
`soundinfo` (a WAV file's format, length, peak and frequency), `mixer`
(an output's volume and mute, `-l` the outputs, `-D N` the default
output, `-r` keeping the change through the system settings service),
`voicetest` (the engine's tests), `effecttest`
(the effects' and 3D audio's) and `equalizer` (above). The tests record what QEMU's HD Audio device plays (its
`wav` audio backend). coretest plays a 1000 Hz tone, a 440 Hz WAV file,
600 and 1500 Hz from two programs at once, then 800, 2000 and 300 Hz at
22.05, 96 and 11.025 kHz as u8, float mono and s24 six-channel samples,
then `voicetest play`: one cycle of 600 Hz at 24 kHz looped 600 times at
twice its pitch, 1200 Hz for half a second. Then two programs record the monitor
(16 kHz mono s16 and 96 kHz six-channel float) while 900 Hz plays, and
`soundinfo` checks both recordings in the guest. Last, 500 Hz on a USB audio device
(`/dev/audio2`), and the default output: with the AC'97 output
(`/dev/audio1`) the default, 700 Hz on `/dev/audio` goes to it (and
`/dev/audiomonitor` records it there); then 1700 Hz on `/dev/audio` and
2500 Hz on `/dev/audio0` play for a second, the default changing to the
AC'97 output half way through, so the HD Audio recording has both for
half a second and 2500 Hz alone for the other half, and the AC'97 one
700 Hz then 1700 Hz. Each output is recorded into a file of its own. Another test
records half a second from `/dev/audioin`: QEMU's microphone codec
(`hda-micro` on the `none` backend) gives silence, at the right rate and
length. `scripts/check-audio.py`
measures each 50 ms of the recording at the expected frequencies
(Goertzel's algorithm) and checks the order, the tones together and the
lengths. `voicetest` on its own renders graphs offline and checks them:
resampling, pitch, volumes, matrices, every filter, the callbacks' order
and the frames played, loops, flushing, 8-bit samples, submix stages and
several sends, send filters, operation sets, a custom effect with its
parameters and tail, and the performance data. `effecttest` measures
each built-in effect (the meter's readings, the limiter's ceiling, the
echo's delays and levels from an impulse, the equalizer's gain in and
out of its band, the reverb's answer, decay and width), tails after
stopping, and the 3D calculations: panning in stereo, 5.1 and 7.1,
distance, curves, cones, emitter channels, the inner radius, Doppler,
and a voice placed and moving to one side.

`make audio-equalizer-test` (tools/AudioEqualizerTest, host) runs the
kernel's equalizer on tones and checks every preset against its
design at -12 and -60 dBFS (within 0.01 dB), the band edges, Flat and
off bit for bit, the settings' validation, overload without overflow,
the limiter's ceiling and recovery and silence staying silent.
`make audio-equalizer-qemu-test` (scripts/test-audio-equalizer.py)
records QEMU's HD Audio at 48 kHz: Flat bit for bit, Bass boost and
bands set by hand within 0.003 dB of their design at six tones, the
output's identity and route, and the Control Panel's graph with a band
dragged and applied (screenshots in
`build/amd64/audio-equalizer-test`). `make hda-codec-test` checks the
Realtek start-up on the model ALC295 (the coefficients written, the
depop's order and delays, EAPD pins).
