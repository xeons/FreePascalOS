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

  Detection follows Linux's drivers/gpu/drm/i915/display/intel_dp.c
  (intel_dp_detect, intel_edp_init_connector), intel_hdmi.c
  (intel_hdmi_detect, intel_hdmi_mode_valid), intel_hotplug.c and
  intel_bios.c's per-port VBT data:

  Copyright 2008-2022 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}
{
  Hotplug follows Linux's drivers/gpu/drm/i915/display/intel_hotplug.c
  (intel_hpd_irq_handler, intel_hpd_irq_storm_detect and the storm's
  re-enable), intel_hotplug_irq.c (bxt_hpd_irq_handler,
  bxt_hpd_irq_setup) and intel_dp.c (intel_dp_hpd_pulse,
  intel_dp_short_pulse, the SST ESI read and acknowledgement,
  intel_dp_handle_link_service_irq, intel_dp_needs_link_retrain's link
  check):

  Copyright 2015 Intel Corporation
  Copyright 2008 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}
{
  The arithmetic of hotplug pulses (docs/architecture/intel-graphics-gen9.md,
  "Outputs and hotplug"): storm counting and what a DP sink's short
  pulse asks for. Pure (host-tested).
}
unit Drivers.IntelHotplugPulses;

{$mode objfpc}

interface

const
  { HPD_STORM_DEFAULT_THRESHOLD, HPD_STORM_DETECT_PERIOD (ms),
    HPD_STORM_REENABLE_DELAY (ms); a long pulse counts 10. }
  StormThreshold = 50;
  StormPeriodMilliseconds = 1000;
  StormReenableMilliseconds = 2 * 60 * 1000;
  StormLongIncrement = 10;
  NanosecondsPerMillisecond = 1000000;
  { DPCD: DP_SINK_COUNT, DP_DEVICE_SERVICE_IRQ_VECTOR,
    DP_LINK_SERVICE_IRQ_VECTOR_ESI0, DP_LANE0_1_STATUS (6 bytes),
    DP_DPCD_REV_12. }
  DpcdSinkCount = $200;
  DpcdDeviceServiceIrqVector = $201;
  DpcdLinkServiceIrqVectorEsi0 = $2005;
  DpcdLaneStatus = $202;
  DpcdLinkStatusBytes = 6;
  DpcdRevision12 = $12;
  { INTEL_DP_DEVICE_SERVICE_IRQ_MASK_SST: DP_AUTOMATED_TEST_REQUEST,
    DP_CP_IRQ, DP_SINK_SPECIFIC_IRQ. }
  DeviceServiceIrqMaskSst = (1 shl 1) or (1 shl 2) or (1 shl 6);
  { INTEL_DP_LINK_SERVICE_IRQ_MASK_SST: RX_CAP_CHANGED,
    LINK_STATUS_CHANGED, HDMI_LINK_STATUS_CHANGED,
    CONNECTED_OFF_ENTRY_REQUESTED, DP_TUNNELING_IRQ. }
  RxCapChanged = 1 shl 0;
  LinkStatusChanged = 1 shl 1;
  LinkServiceIrqMaskSst = RxCapChanged or LinkStatusChanged or (1 shl 3) or (1 shl 4) or (1 shl 5);

{ DP_GET_SINK_COUNT of a DP_SINK_COUNT value. }
function DpSinkCountOf(Value: Byte): LongInt;
{ intel_hpd_irq_storm_detect for one pulse at Now (ClockNanoseconds):
  long pulses count 10, short ones nothing (short storms are off with
  DP MST); True when the count passes the threshold (a storm). }
function CountHotplugStorm(var Count: LongWord; var Start: QWord; Now: QWord; Long: Boolean): Boolean;
{ What intel_dp_short_pulse does with the SST ESI bytes (DP_SINK_COUNT,
  DP_DEVICE_SERVICE_IRQ_VECTOR, -, DP_LINK_SERVICE_IRQ_VECTOR_ESI0):
  the vectors masked to what is acknowledged (SST masks); True in
  Reprobe when a full detection is needed (sink count changed,
  RX_CAP_CHANGED). }
procedure DecodeDpShortPulse(var Esi: array of Byte; SinkCount: LongInt; out Reprobe: Boolean);

implementation

function DpSinkCountOf(Value: Byte): LongInt;
begin
  Result := ((Value and $80) shr 1) or (Value and $3F);
end;

function CountHotplugStorm(var Count: LongWord; var Start: QWord; Now: QWord; Long: Boolean): Boolean;
begin
  { hpd_short_storm_enabled is !HAS_DP_MST: off on Broxton and Gemini
    Lake. }
  if not Long then
    Exit(False);
  if (Now < Start) or (Now - Start > QWord(StormPeriodMilliseconds) * NanosecondsPerMillisecond) then
  begin
    Start := Now;
    Count := 0;
  end;
  Inc(Count, StormLongIncrement);
  Result := Count > StormThreshold;
end;

procedure DecodeDpShortPulse(var Esi: array of Byte; SinkCount: LongInt; out Reprobe: Boolean);
begin
  Esi[1] := Esi[1] and DeviceServiceIrqMaskSst;
  Esi[3] := Esi[3] and LinkServiceIrqMaskSst;
  Reprobe := (SinkCount >= 0) and (DpSinkCountOf(Esi[0]) <> SinkCount);
  { "Force checking the link status for DPCD_REV < 1.2". }
  Esi[3] := Esi[3] or LinkStatusChanged;
  if (Esi[3] and RxCapChanged) <> 0 then
    Reprobe := True;
end;

end.
