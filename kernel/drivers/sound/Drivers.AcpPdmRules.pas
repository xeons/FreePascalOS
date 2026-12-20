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
  The AMD audio coprocessor (ACP 6.3, Ryzen 7040 "Phoenix") and its
  digital microphones: the registers, and every decision about them
  that does not touch the hardware (Drivers.AcpPdm does), so that the
  host test (make acp-audio-test) checks them.

  The register offsets are those of Linux's
  include/sound/acp63_chip_offset_byte.h and sound/soc/amd/ps/acp63.h
  (GPL-2.0-or-later); what is done with them follows the behaviour of
  its ps-pdm-dma.c and pci-ps.c:

  - whether the machine wires microphones to the PDM interface:
    ACP_PIN_CONFIG says how the pins are used, and the ACPI device
    below the ACP with address 2 must say "acp-audio-device-type" 2
    (a digital microphone) in its _DSD;
  - powering on (the power gating state machine), the soft reset and
    its acknowledgement;
  - the page table the ACP's address translation reads the ring
    through (each 4 KiB page an entry of two words);
  - how far the microphones' DMA went (a 64-bit byte counter that only
    grows) and what of it is new, or lost to an overrun;
  - the samples: 32-bit, two channels, made 16-bit with a gain.
}
unit Drivers.AcpPdmRules;

{$mode objfpc}
{$pointermath on}

interface

const
  AcpVendorAmd = $1022;
  AcpDeviceId = $15E2;
  { The ACP 6.3 (other revisions are other ACPs: 6.2 is 0x62, the Rembrandt
    one 0x6F...). }
  AcpRevision63 = $63;

  { Registers, from BAR 0. }
  AcpSoftReset = $1000;
  AcpControl = $1004;
  AcpZscDspControl = $1014;
  AcpPgfsmControl = $1024;
  AcpPgfsmStatus = $1028;
  AcpPinConfig = $1440;
  AcpExternalInterruptEnable = $1A00;
  AcpExternalInterruptControl = $1A04;
  AcpExternalInterruptStatus = $1A0C;
  AcpPageSizeGroup1 = $0C00;
  AcpBaseAddressGroup1 = $0C04;
  AcpAddressTranslationControl = $0C40;
  AcpWovPdmEnable = $2C04;
  AcpWovPdmDmaEnable = $2C08;
  AcpWovRingBufferAddress = $2C0C;
  AcpWovRingBufferSize = $2C10;
  AcpWovLinearPositionHigh = $2C18;
  AcpWovLinearPositionLow = $2C1C;
  AcpWovWatermarkSize = $2C20;
  AcpWovFifoFlush = $2C24;
  AcpWovChannelCount = $2C28;
  AcpWovDecimationFactor = $2C2C;
  AcpWovMiscControl = $2C5C;
  AcpWovClockControl = $2C60;
  { The page table: in the ACP's scratch memory. }
  AcpScratchRegister0 = $10000;

  { Values. }
  AcpSoftResetMask = $00010001;
  AcpPgfsmStatusMask = 3;
  AcpPgfsmPowerOn = 1;
  AcpPdmDmaEnableStatus = 2;
  AcpPageSize4K = 2;
  { Where the page table sits in the ACP's address space, and where
    the ring is seen through it. }
  AcpPageTableBase = $03800000;
  AcpPdmWindow = $04000000;
  AcpPdmDecimation = 2;
  { The channel count register's value for two channels. }
  AcpPdmTwoChannels = 0;
  AcpPdmClockEnable = 7;
  { The microphones' gain (WOV_MISC_CTRL bits 4:3), Linux's default. }
  AcpPdmGainField = 3;
  AcpPdmGainShift = 3;
  AcpPdmGainMask = $18;

  { The ACPI device below the ACP for its microphones, and the property
    and value that say it is one. }
  AcpMicrophoneAddress = 2;
  AcpAudioDeviceTypePdm = 2;

  AcpPageBytes = 4096;
  { The ring: 16 pages, 64 KiB, 170 ms of 32-bit stereo at 48 kHz (the
    capture thread reads it every 50 ms); the watermark at half. }
  AcpRingPages = 16;
  AcpRingBytes = AcpRingPages * AcpPageBytes;
  AcpFrameBytes = 8;

type
  TAcpPowerState = (AcpPoweredOn, AcpPoweringOn, AcpPoweredOff, AcpPoweringOff);

  TAcpMicrophoneVerdict = (
    AcpMicrophonesPresent,
    { The pins are not wired for PDM microphones (SoundWire, or nothing). }
    AcpNoPdmPins,
    { No ACPI namespace, or no device with address 2 below the ACP. }
    AcpNoMicrophoneDevice,
    { The device is there but its _DSD does not say a PDM microphone. }
    AcpNotPdmDevice);

  PPdmSample16 = ^SmallInt;

  TAcpPageTableEntry = record
    Low: LongWord;
    High: LongWord;
  end;

{ The power gating state from ACP_PGFSM_STATUS. }
function AcpPowerStateOf(Status: LongWord): TAcpPowerState;
{ Whether the power-on request must be written (not when on, nor when
  already powering on). }
function AcpPowerOnNeeded(Status: LongWord): Boolean;
{ ACP_SOFT_RESET acknowledges the reset (both bits), then its release. }
function AcpSoftResetAcknowledged(Value: LongWord): Boolean;
function AcpSoftResetReleased(Value: LongWord): Boolean;
{ What ACP_PIN_CONFIG says of the PDM interface. }
function AcpPinConfigHasPdm(PinConfig: LongWord): Boolean;
{ Whether to use the microphones: the pins, whether a device with
  address 2 was found, and its "acp-audio-device-type" (-1: none). }
function AcpMicrophoneVerdict(PinConfig: LongWord; HasDevice: Boolean; DeviceType: Int64): TAcpMicrophoneVerdict;
function AcpMicrophoneVerdictText(Verdict: TAcpMicrophoneVerdict): PChar;
{ The entry for the page at bus address Address. }
function AcpPageTableEntryFor(Address: QWord): TAcpPageTableEntry;
{ What to read of the ring: the DMA's 64-bit byte counter was read at
  Previous before and is now Current. Start is where reading begins
  and the result how many bytes: from Previous normally; from 0 if the
  counter is below Previous (it started again with the DMA); and, if
  more came than the ring holds (Lost), only the latest ring less a
  page (the hardware may be writing that one). Whole frames. }
function AcpCaptureSpan(Previous, Current: QWord; out Start: QWord; out Lost: Boolean): QWord;
{ The microphones' setting of WOV_MISC_CTRL from its present value. }
function AcpMiscControlWithGain(Value: LongWord): LongWord;
{ Frames frames of 32-bit stereo to 16-bit, scaled by Gain percent
  (DefaultGain unchanged), saturating. }
procedure ConvertPdmSamples(Source: PLongInt; Target: PPdmSample16; Frames: LongWord; Gain, UnityGain: LongWord);

implementation

function AcpPowerStateOf(Status: LongWord): TAcpPowerState;
begin
  case Status and AcpPgfsmStatusMask of
    0: Result := AcpPoweredOn;
    1: Result := AcpPoweringOn;
    2: Result := AcpPoweredOff;
  else
    Result := AcpPoweringOff;
  end;
end;

function AcpPowerOnNeeded(Status: LongWord): Boolean;
begin
  Result := (Status <> 0) and (AcpPowerStateOf(Status) <> AcpPoweringOn);
end;

function AcpSoftResetAcknowledged(Value: LongWord): Boolean;
begin
  Result := (Value and AcpSoftResetMask) = AcpSoftResetMask;
end;

function AcpSoftResetReleased(Value: LongWord): Boolean;
begin
  Result := (Value and AcpSoftResetMask) = 0;
end;

function AcpPinConfigHasPdm(PinConfig: LongWord): Boolean;
begin
  case PinConfig of
    { PDM only. }
    4, 5, 10, 11,
    { PDM beside SoundWire. }
    6, 7, 8, 12, 13, 14:
      Result := True;
  else
    Result := False;
  end;
end;

function AcpMicrophoneVerdict(PinConfig: LongWord; HasDevice: Boolean; DeviceType: Int64): TAcpMicrophoneVerdict;
begin
  if not AcpPinConfigHasPdm(PinConfig) then
    Result := AcpNoPdmPins
  else if not HasDevice then
    Result := AcpNoMicrophoneDevice
  else if DeviceType <> AcpAudioDeviceTypePdm then
    Result := AcpNotPdmDevice
  else
    Result := AcpMicrophonesPresent;
end;

function AcpMicrophoneVerdictText(Verdict: TAcpMicrophoneVerdict): PChar;
begin
  case Verdict of
    AcpMicrophonesPresent: Result := 'PDM microphones';
    AcpNoPdmPins: Result := 'the pin configuration has no PDM microphones';
    AcpNoMicrophoneDevice: Result := 'ACPI has no microphone device (address 2) below it';
    AcpNotPdmDevice: Result := 'its ACPI device is not a PDM microphone (acp-audio-device-type)';
  else
    Result := '?';
  end;
end;

function AcpPageTableEntryFor(Address: QWord): TAcpPageTableEntry;
begin
  Result.Low := LongWord(Address and $FFFFFFFF);
  Result.High := LongWord(Address shr 32) or $80000000;
end;

function AcpCaptureSpan(Previous, Current: QWord; out Start: QWord; out Lost: Boolean): QWord;
begin
  Lost := False;
  if Current < Previous then
    Previous := 0;
  Result := Current - Previous;
  if Result > AcpRingBytes - AcpPageBytes then
  begin
    Lost := True;
    Result := AcpRingBytes - AcpPageBytes;
  end;
  Result := Result - Result mod AcpFrameBytes;
  Start := Current - Result;
  if not Lost then
    Start := Previous;
end;

function AcpMiscControlWithGain(Value: LongWord): LongWord;
begin
  Result := (Value and not LongWord(AcpPdmGainMask)) or (AcpPdmGainField shl AcpPdmGainShift);
end;

procedure ConvertPdmSamples(Source: PLongInt; Target: PPdmSample16; Frames: LongWord; Gain, UnityGain: LongWord);
var
  Index: LongWord;
  Sample: Int64;
begin
  if UnityGain = 0 then
    UnityGain := 1;
  Index := 0;
  while Index < Frames * 2 do
  begin
    Sample := (Int64(Source[Index]) div 65536) * Gain div UnityGain;
    if Sample > 32767 then
      Sample := 32767
    else if Sample < -32768 then
      Sample := -32768;
    Target[Index] := SmallInt(Sample);
    Inc(Index);
  end;
end;

end.
