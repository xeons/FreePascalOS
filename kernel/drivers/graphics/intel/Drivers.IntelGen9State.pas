{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.
}

{
  The Intel driver's records of Gen9 LP mode setting
  (docs/architecture/intel-graphics-gen9.md, "Mode setting"): the
  outputs (one per DDI port the VBT lists, A to C), the eDP panel's power
  sequencer and backlight, the pipes' DDB shares, the watermark
  latencies and the hotplug state. Part of TIntelGpu.
}
unit Drivers.IntelGen9State;

{$mode objfpc}

interface

uses
  Abi.Graphics,
  Kernel.Mutex,
  Kernel.Events,
  Drivers.IntelPanelPowerTimings,
  Drivers.IntelGen9Watermarks,
  Drivers.IntelGen9Ddb,
  Drivers.IntelGen9Dpll,
  Drivers.IntelDpTraining,
  Drivers.IntelGen9DdiValues,
  Drivers.EdidCta,
  Drivers.IntelHdmiPlan,
  Drivers.IntelGen9PowerMap,
  Drivers.IntelGen9DisplayCore;

const
  Gen9Ports = 3;
  Gen9Pipes = 3;
  Gen9DpcdBytes = 16;

type
  TGen9OutputKind = (Gen9OutputNone, Gen9OutputEdp, Gen9OutputDisplayPort, Gen9OutputHdmi);

  { An eDP panel's power sequencer (struct intel_pps's state). }
  TIntelPanelPower = record
    { The sequencer (0 or 1), -1 before it is chosen. }
    Sequencer: LongInt;
    Plan: TPanelPowerPlan;
    { Uptime (ms) when the panel power went off, came on, and the
      backlight went off (panel_power_off_time, last_power_on,
      last_backlight_off). }
    PowerOffTime: QWord;
    LastPowerOnTime: QWord;
    LastBacklightOffTime: QWord;
    { bxt_pps_reset: the sequencer's registers were lost (DC9) and are
      programmed again before its next use. }
    ResetPending: Boolean;
  end;

  { The BXT PWM backlight (struct intel_panel's backlight). }
  TIntelGen9Backlight = record
    Present: Boolean;
    Controller: LongInt;
    ActiveLowPwm: Boolean;
    UtilityPinActiveLow: Boolean;
    { pwm_level_max/min (= max/min for the PWM backlight) and the level
      now, in PWM clocks. }
    Maximum: LongWord;
    Minimum: LongWord;
    Level: LongWord;
    Enabled: Boolean;
    { The pipe the panel is on (the utility pin's pipe for controller
      1). }
    Pipe: LongInt;
    Registered: Boolean;
  end;

  TIntelGen9Output = record
    Kind: TGen9OutputKind;
    Port: LongInt;
    AuxIndex: LongInt;
    DdcPin: Byte;
    LaneReversal: Boolean;
    HdmiLevelShift: LongInt;
    { The VBT's DP rate limit (0: none). }
    MaximumLinkRate: LongWord;
    { The VBT's HDMI clock and DP lane limits (0: none). }
    HdmiMaximumClock: LongWord;
    DpMaximumLanes: LongWord;
    Encoder: LongInt;
    Connector: LongInt;
    { What detection last saw. }
    Connected: Boolean;
    HasEdid: Boolean;
    { The base block and the valid extension blocks after it, and what
      the CTA ones say about the sink. }
    EdidBlocks: LongInt;
    Edid: array[0..EdidMostBlocks * EdidBlockBytes - 1] of Byte;
    Sink: TCtaSinkInfo;
    HasDpcd: Boolean;
    Dpcd: array[0..Gen9DpcdBytes - 1] of Byte;
    { DP: DP_GET_SINK_COUNT of DP_SINK_COUNT at the last detection, when
      the sink has one (drm_dp_read_sink_count_cap); -1 otherwise. }
    SinkCount: LongInt;
    { eDP: DP_EDP_DPCD_REV (700h; 0 unread, 3 eDP 1.4). }
    EdpRevision: Byte;
    { The eDP 1.4 panel's DP_SUPPORTED_LINK_RATES (none: LINK_BW_SET). }
    SinkRates: TGen9DpRates;
    { The pipe it is lit on (-1: dark) and the link it runs. }
    Pipe: LongInt;
    LinkRate: LongWord;
    Lanes: LongWord;
    Levels: TDpLaneLevels;
    PortClock: LongWord;
    BitsPerPixel: LongWord;
    Pll: TBroxtonPllState;
    { The transcoder it is lit through (the eDP transcoder for port A),
      the mode, and DDI_BUF_CTL without its enable bit. }
    Transcoder: LongInt;
    Mode: TDrmModeModeinfo;
    DdiBuffer: LongWord;
    { HDMI: what the pipe sends (signalling, infoframes, scrambling). }
    Hdmi: TIntelHdmiPlan;
    { The sink did not take its SCDC settings, or did not report
      scrambled data in time. }
    ScdcFailed: Boolean;
    ScramblingUnseen: Boolean;
    { The firmware lit it (its PLL and link are the firmware's). }
    FirmwareLit: Boolean;
  end;

  TIntelGen9Display = record
    { The Gen9 LP mode setting path is in use (intel.modeset=on). }
    Enabled: Boolean;
    { Mode sets and hotplug handling, one at a time. }
    Lock: TMutex;
    OutputCount: LongInt;
    Outputs: array[0..Gen9Ports - 1] of TIntelGen9Output;
    Panel: TIntelPanelPower;
    Backlight: TIntelGen9Backlight;
    { Each pipe's DDB share as programmed (Finish = Start: none). }
    PipeDdb: array[0..Gen9Pipes - 1] of TGen9DdbEntry;
    { The output each pipe lights (-1: dark). }
    PipeOutput: array[0..Gen9Pipes - 1] of LongInt;
    Latencies: TGen9Latencies;
    LatenciesRead: Boolean;
    { GEN8_DE_PORT_ISR's live hotplug bits the hotplug thread last saw. }
    HotplugLive: LongWord;
    { Set by the interrupt (bit = port): the pins that pulsed, and of
      those the long pulses (bxt_port_hotplug_long_detect). }
    PendingHotplugPins: PtrUInt;
    PendingHotplugLong: PtrUInt;
    { Signalled by the interrupt's deferred call when pins pulsed. }
    HotplugWakeup: TEvent;
    { The hotplug interrupts are on (else the lines are polled). }
    HotplugInterrupts: Boolean;
    { intel_hpd_irq_storm_detect per port: the count in the period that
      began at StormStart, and while a storm's pin is polled instead,
      the time its interrupt comes back (ClockNanoseconds; 0: enabled). }
    StormCount: array[0..Gen9Ports - 1] of LongWord;
    StormStart: array[0..Gen9Ports - 1] of QWord;
    StormUntil: array[0..Gen9Ports - 1] of QWord;
    { The CDCLK display audio forced (glk_force_audio_cdclk; 0: none). }
    AudioCdclkMinimum: LongWord;
    HotplugThreadStarted: Boolean;
    HotplugEnded: TEvent;
    { intel_encoder_block_all_hpds while suspended; a resync makes the
      hotplug thread compare every live line with what it saw last. }
    HotplugBlocked: Boolean;
    HotplugResync: Boolean;
    { The display power wells (Drivers.IntelGen9Power): their state and
      lock, whether they are managed, the delayed puts' thread. }
    Power: TGen9DisplayPower;
    PowerLock: TMutex;
    PowerReady: Boolean;
    PowerWakeup: TEvent;
    PowerThreadStarted: Boolean;
    PowerEnded: TEvent;
    { ClockNanoseconds when the delayed puts are due (0: none). }
    AsyncPutDue: QWord;
    { The domains each lit pipe holds; audio's and the awake GT's. }
    PipeDomains: array[0..Gen9Pipes - 1] of TGen9PowerDomains;
    AudioPowerHeld: Boolean;
    GtInterruptsHeld: Boolean;
    { Between the driver's suspend and resume. }
    Suspended: Boolean;
  end;

implementation

end.
