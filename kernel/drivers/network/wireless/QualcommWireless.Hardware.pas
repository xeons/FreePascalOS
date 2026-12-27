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
  ath11k's PCI side without the kernel (Linux 7.3.7's
  drivers/net/wireless/ath/ath11k pci.c, pcic.c, pci.h, pcic.h, mhi.c,
  mhi.h, BSD-3-Clause-Clear): the device table and the chip revision
  read from TCSR_SOC_HW_VERSION and TCSR_SOC_HW_SUB_VER, the MSI user
  assignments, the windowed register access (ath11k_pcic_read32 and
  write32 with the window register at 0x310c, the static window map of
  QCN9074), the reset sequence (ath11k_pci_sw_reset: LTSSM, interrupt
  clear, QFPROM power, the L1SS fix, the BHIe vectors, the debug
  registers, the SoC global reset, MHICTRL reset), and the MHI
  controller configurations of QCA6390 and QCN9074. The driver gives
  the BAR access and the delay.
}
unit QualcommWireless.Hardware;

{$mode objfpc}

interface

uses
  Mhi.Definitions,
  Mhi.Host,
  QualcommWireless.HardwareTables;

const
  QualcommVendor = $17CB;
  Qca6390DeviceId = $1101;
  Wcn6855DeviceId = $1103;
  Qcn9074DeviceId = $1104;
  Ath11kPciBar = 0;
  Ath11kPciDmaMask = 36;
  Ath11kPciCoherentDmaMask = 32;
  TcsrSocHardwareVersion = $0224;
  TcsrSocHardwareSubVersion = $1910010;
  { pci.h. }
  PcieSocGlobalReset = $3008;
  PcieSocGlobalResetValue = 1;
  WlaonWarmSoftwareEntry = $1F80504;
  WlaonSocResetCause = $01F8060C;
  PcieQ6CookieAddress = $01F80500;
  PcieQ6CookieData = $C0000000;
  PcieSocWakeLocal = $3004;
  PciePcieParfLtssm = $1E081B0;
  ParmLtssmValue = $111;
  GccPcieHotReset = $1E402BC;
  GccPcieHotResetValue = $10;
  PciePcieInterruptAllClear = $1E08228;
  PcieInterruptClearAll = $FFFFFFFF;
  PcieQserdesSysclkEnableSelectValue = $10;
  PcieQserdesSysclkEnableSelectMask = $FFFFFFFF;
  PciePcsOscillatorDetectConfig1Value = $02;
  PciePcsOscillatorDetectConfig2Value = $52;
  PciePcsOscillatorDetectConfig4Value = $FF;
  PciePcsOscillatorDetectConfigMask = $000000FF;
  WlaonQfpromPowerControl = $01F8031C;
  QfpromPowerControlVdd4BlowMask = $4;
  { pcic.h. }
  Ath11kPciIrqCe0Offset = 3;
  Ath11kPciIrqDpOffset = 14;
  Ath11kPciCeWakeIrq = 2;
  Ath11kPciWindowEnableBit = $40000000;
  Ath11kPciWindowRegisterAddress = $310C;
  Ath11kPciWindowValueMask = $01F80000;
  Ath11kPciWindowValueShift = 19;
  Ath11kPciWindowStart = $80000;
  Ath11kPciWindowRangeMask = $7FFFF;
  Ath11kPciAccessAlwaysOff = $FE0;
  { hal.h. }
  HalSeqWcssUmacOffset = $00A00000;
  HalCeWfssCeRegisterBase = $01B80000;
  { mhi.h and mhi.c. }
  PcieTransmitVectorDoorbell = $360;
  PcieTransmitVectorStatus = $368;
  PcieReceiveVectorDoorbell = $394;
  PcieReceiveVectorStatus = $39C;
  Ath11kMhiStatus = $48;
  Ath11kMhiControl = $38;
  Ath11kMhiControlResetMask = $2;
  Ath11kMhiTimeoutDefaultMs = 20000;
  Ath11kRddmDumpSize = $420000;
  Ath11kMhiCallbackInvalid = $FF;
  Ath11kSblSize = 512 * 1024;
  Ath11kIpcrOutbound = 20;
  Ath11kIpcrInbound = 21;
  Ath11kUnsupported = -95;
  Ath11kTimedOut = -110;

type
  { struct ath11k_msi_user and ath11k_msi_config. }
  TAth11kMsiUser = record
    Name: PChar;
    VectorCount: LongWord;
    BaseVector: LongWord;
  end;
  TAth11kMsiConfiguration = record
    TotalVectors: LongWord;
    UserCount: Integer;
    Users: array[0..3] of TAth11kMsiUser;
    HardwareRevision: LongWord;
  end;
  PAth11kMsiConfiguration = ^TAth11kMsiConfiguration;

  TAth11kReadBar = function(Context: Pointer; Offset: LongWord): LongWord;
  TAth11kWriteBar = procedure(Context: Pointer; Offset, Value: LongWord);
  TAth11kDelay = procedure(Context: Pointer; Milliseconds: LongWord);
  { The ops that wake the device past ACCESS_ALWAYS_OFF once
    ATH11K_FLAG_DEVICE_INIT_DONE is set (mhi_device_get_sync/put). }
  TAth11kWake = function(Context: Pointer): Integer;
  TAth11kRelease = procedure(Context: Pointer);

  { The register side of struct ath11k_pci and ath11k_base. }
  TAth11kRegisterAccess = record
    Context: Pointer;
    ReadBar: TAth11kReadBar;
    WriteBar: TAth11kWriteBar;
    Delay: TAth11kDelay;
    Wake: TAth11kWake;
    Release: TAth11kRelease;
    Parameters: PAth11kHardwareParameters;
    Registers: PAth11kHardwareRegisters;
    RegisterWindow: LongWord;
    DeviceInitDone: Boolean;
  end;

const
  { pcic.c's ath11k_msi_config. }
  Ath11kMsiConfigurations: array[0..6] of TAth11kMsiConfiguration = (
    (TotalVectors: 32; UserCount: 4; Users: ((Name: 'MHI'; VectorCount: 3; BaseVector: 0),
      (Name: 'CE'; VectorCount: 10; BaseVector: 3), (Name: 'WAKE'; VectorCount: 1; BaseVector: 13),
      (Name: 'DP'; VectorCount: 18; BaseVector: 14)); HardwareRevision: Ath11kHardwareQca6390Hw20),
    (TotalVectors: 16; UserCount: 3; Users: ((Name: 'MHI'; VectorCount: 3; BaseVector: 0),
      (Name: 'CE'; VectorCount: 5; BaseVector: 3), (Name: 'DP'; VectorCount: 8; BaseVector: 8),
      (Name: nil; VectorCount: 0; BaseVector: 0)); HardwareRevision: Ath11kHardwareQcn9074Hw10),
    (TotalVectors: 32; UserCount: 4; Users: ((Name: 'MHI'; VectorCount: 3; BaseVector: 0),
      (Name: 'CE'; VectorCount: 10; BaseVector: 3), (Name: 'WAKE'; VectorCount: 1; BaseVector: 13),
      (Name: 'DP'; VectorCount: 18; BaseVector: 14)); HardwareRevision: Ath11kHardwareWcn6855Hw20),
    (TotalVectors: 32; UserCount: 4; Users: ((Name: 'MHI'; VectorCount: 3; BaseVector: 0),
      (Name: 'CE'; VectorCount: 10; BaseVector: 3), (Name: 'WAKE'; VectorCount: 1; BaseVector: 13),
      (Name: 'DP'; VectorCount: 18; BaseVector: 14)); HardwareRevision: Ath11kHardwareWcn6855Hw21),
    (TotalVectors: 28; UserCount: 2; Users: ((Name: 'CE'; VectorCount: 10; BaseVector: 0),
      (Name: 'DP'; VectorCount: 18; BaseVector: 10), (Name: nil; VectorCount: 0; BaseVector: 0),
      (Name: nil; VectorCount: 0; BaseVector: 0)); HardwareRevision: Ath11kHardwareWcn6750Hw10),
    (TotalVectors: 32; UserCount: 4; Users: ((Name: 'MHI'; VectorCount: 3; BaseVector: 0),
      (Name: 'CE'; VectorCount: 10; BaseVector: 3), (Name: 'WAKE'; VectorCount: 1; BaseVector: 13),
      (Name: 'DP'; VectorCount: 18; BaseVector: 14)); HardwareRevision: Ath11kHardwareQca2066Hw21),
    (TotalVectors: 32; UserCount: 4; Users: ((Name: 'MHI'; VectorCount: 3; BaseVector: 0),
      (Name: 'CE'; VectorCount: 10; BaseVector: 3), (Name: 'WAKE'; VectorCount: 1; BaseVector: 13),
      (Name: 'DP'; VectorCount: 18; BaseVector: 14)); HardwareRevision: Ath11kHardwareQca6698aqHw21));
  { pci.c's msi_config_one_msi. }
  Ath11kOneMsiConfiguration: TAth11kMsiConfiguration = (
    TotalVectors: 1; UserCount: 4; Users: ((Name: 'MHI'; VectorCount: 3; BaseVector: 0),
      (Name: 'CE'; VectorCount: 1; BaseVector: 0), (Name: 'WAKE'; VectorCount: 1; BaseVector: 0),
      (Name: 'DP'; VectorCount: 1; BaseVector: 0)); HardwareRevision: 0);

function Ath11kIsSupportedDevice(Vendor, Device: Word): Boolean;
{ ath11k_pci_probe's revision: from the device id and, for QCA6390 and
  WCN6855, TCSR_SOC_HW_VERSION (and TCSR_SOC_HW_SUB_VER); negative when
  the revision is not supported. Read with the access set up but no
  parameters yet (offsets below the window or through window 0). }
function Ath11kReadHardwareRevision(var Access: TAth11kRegisterAccess; Device: Word; out Major, Minor,
  SubVersion: LongWord): Integer;
function Ath11kFindParameters(HardwareRevision: LongWord): PAth11kHardwareParameters;
function Ath11kFindMsiConfiguration(HardwareRevision: LongWord): PAth11kMsiConfiguration;
{ ath11k_pcic_get_user_msi_assignment: false if the user is not there. }
function Ath11kUserMsiAssignment(Configuration: PAth11kMsiConfiguration; Name: PChar; EndpointBaseData: LongWord;
  out VectorCount, UserBaseData, BaseVector: LongWord): Boolean;
{ ath11k_pcic_read32 and write32. }
function Ath11kRead32(var Access: TAth11kRegisterAccess; Offset: LongWord): LongWord;
procedure Ath11kWrite32(var Access: TAth11kRegisterAccess; Offset, Value: LongWord);
{ ath11k_pci_get_window_start. }
function Ath11kWindowStart(const Access: TAth11kRegisterAccess; Offset: LongWord): LongWord;
procedure Ath11kSelectStaticWindow(var Access: TAth11kRegisterAccess);
{ ath11k_pci_sw_reset. }
procedure Ath11kSoftwareReset(var Access: TAth11kRegisterAccess; PowerOn: Boolean);
{ ath11k_pci_force_wake. }
procedure Ath11kForceWake(var Access: TAth11kRegisterAccess);
{ mhi.c's controller configuration for the revision; false when none. }
function Ath11kMhiConfiguration(HardwareRevision: LongWord; out Configuration: TMhiControllerConfiguration): Boolean;
{ ath11k_mhi_register's controller fields. }
procedure Ath11kPrepareMhiController(var Controller: TMhiController; DmaMask: QWord; Firmware: PByte;
  FirmwareSize: PtrUInt);

implementation

uses
  Runtime.Memory;

function Ath11kIsSupportedDevice(Vendor, Device: Word): Boolean;
begin
  Result := (Vendor = QualcommVendor) and
    ((Device = Qca6390DeviceId) or (Device = Wcn6855DeviceId) or (Device = Qcn9074DeviceId));
end;

function Ath11kReadHardwareRevision(var Access: TAth11kRegisterAccess; Device: Word; out Major, Minor,
  SubVersion: LongWord): Integer;
var
  Version: LongWord;
begin
  Major := 0;
  Minor := 0;
  SubVersion := 0;
  case Device of
    Qcn9074DeviceId:
      Exit(Ath11kHardwareQcn9074Hw10);
    Qca6390DeviceId, Wcn6855DeviceId:
      begin
        Version := Ath11kRead32(Access, TcsrSocHardwareVersion);
        Major := (Version shr 8) and $F;
        Minor := Version and $FF;
        if Major <> 2 then
          Exit(Ath11kUnsupported);
        if Device = Qca6390DeviceId then
          Exit(Ath11kHardwareQca6390Hw20);
        case Minor of
          $00, $01:
            Result := Ath11kHardwareWcn6855Hw20;
          $10, $11:
            begin
              SubVersion := Ath11kRead32(Access, TcsrSocHardwareSubVersion);
              case SubVersion of
                $1019A0E1, $1019B0E1, $1019C0E1, $1019D0E1:
                  Result := Ath11kHardwareQca2066Hw21;
                $001E60E1:
                  Result := Ath11kHardwareQca6698aqHw21;
              else
                Result := Ath11kHardwareWcn6855Hw21;
              end;
            end;
        else
          Result := Ath11kUnsupported;
        end;
      end;
  else
    Result := Ath11kUnsupported;
  end;
end;

function Ath11kFindParameters(HardwareRevision: LongWord): PAth11kHardwareParameters;
var
  Index: Integer;
begin
  for Index := 0 to Ath11kHardwareParameterCount - 1 do
    if Ath11kHardwareParameterTable[Index].HardwareRevision = HardwareRevision then
      Exit(@Ath11kHardwareParameterTable[Index]);
  Result := nil;
end;

function Ath11kFindMsiConfiguration(HardwareRevision: LongWord): PAth11kMsiConfiguration;
var
  Index: Integer;
begin
  for Index := 0 to High(Ath11kMsiConfigurations) do
    if Ath11kMsiConfigurations[Index].HardwareRevision = HardwareRevision then
      Exit(@Ath11kMsiConfigurations[Index]);
  Result := nil;
end;

function SameName(A, B: PChar): Boolean;
begin
  if (A = nil) or (B = nil) then
    Exit(False);
  while (A^ <> #0) and (A^ = B^) do
  begin
    Inc(A);
    Inc(B);
  end;
  Result := A^ = B^;
end;

function Ath11kUserMsiAssignment(Configuration: PAth11kMsiConfiguration; Name: PChar; EndpointBaseData: LongWord;
  out VectorCount, UserBaseData, BaseVector: LongWord): Boolean;
var
  Index: Integer;
begin
  VectorCount := 0;
  UserBaseData := 0;
  BaseVector := 0;
  for Index := 0 to Configuration^.UserCount - 1 do
    if SameName(Configuration^.Users[Index].Name, Name) then
    begin
      VectorCount := Configuration^.Users[Index].VectorCount;
      BaseVector := Configuration^.Users[Index].BaseVector;
      UserBaseData := BaseVector + EndpointBaseData;
      Exit(True);
    end;
  Result := False;
end;

function Ath11kWindowStart(const Access: TAth11kRegisterAccess; Offset: LongWord): LongWord;
begin
  if (Access.Parameters = nil) or not Access.Parameters^.StaticWindowMap then
    Exit(Ath11kPciWindowStart);
  if (Offset xor HalSeqWcssUmacOffset) < Ath11kPciWindowRangeMask then
    Result := 3 * Ath11kPciWindowStart
  else if (Access.Registers <> nil) and
    ((Offset xor Access.Registers^.HalSeqWcssUmacCe0SrcReg) < Ath11kPciWindowRangeMask) then
    Result := 2 * Ath11kPciWindowStart
  else
    Result := Ath11kPciWindowStart;
end;

procedure SelectWindow(var Access: TAth11kRegisterAccess; Offset: LongWord);
var
  Window: LongWord;
begin
  Window := (Offset and Ath11kPciWindowValueMask) shr Ath11kPciWindowValueShift;
  if Window <> Access.RegisterWindow then
  begin
    Access.WriteBar(Access.Context, Ath11kPciWindowRegisterAddress, Ath11kPciWindowEnableBit or Window);
    Access.ReadBar(Access.Context, Ath11kPciWindowRegisterAddress);
    Access.RegisterWindow := Window;
  end;
end;

{ __ath11k_pcic_read32 and the window ops (the window lock is the
  driver's: one thread does register access). }
function RawRead32(var Access: TAth11kRegisterAccess; Offset: LongWord): LongWord;
var
  Start: LongWord;
begin
  if Offset < Ath11kPciWindowStart then
    Exit(Access.ReadBar(Access.Context, Offset));
  Start := Ath11kWindowStart(Access, Offset);
  if Start = Ath11kPciWindowStart then
    SelectWindow(Access, Offset);
  Result := Access.ReadBar(Access.Context, Start + (Offset and Ath11kPciWindowRangeMask));
end;

procedure RawWrite32(var Access: TAth11kRegisterAccess; Offset, Value: LongWord);
var
  Start: LongWord;
begin
  if Offset < Ath11kPciWindowStart then
  begin
    Access.WriteBar(Access.Context, Offset, Value);
    Exit;
  end;
  Start := Ath11kWindowStart(Access, Offset);
  if Start = Ath11kPciWindowStart then
    SelectWindow(Access, Offset);
  Access.WriteBar(Access.Context, Start + (Offset and Ath11kPciWindowRangeMask), Value);
end;

function Ath11kRead32(var Access: TAth11kRegisterAccess; Offset: LongWord): LongWord;
var
  WakeRequired: Boolean;
  Status: Integer;
begin
  Status := 0;
  WakeRequired := Access.DeviceInitDone and (Offset >= Ath11kPciAccessAlwaysOff);
  if WakeRequired and Assigned(Access.Wake) then
    Status := Access.Wake(Access.Context);
  Result := RawRead32(Access, Offset);
  if WakeRequired and (Status = 0) and Assigned(Access.Release) then
    Access.Release(Access.Context);
end;

procedure Ath11kWrite32(var Access: TAth11kRegisterAccess; Offset, Value: LongWord);
var
  WakeRequired: Boolean;
  Status: Integer;
begin
  Status := 0;
  WakeRequired := Access.DeviceInitDone and (Offset >= Ath11kPciAccessAlwaysOff);
  if WakeRequired and Assigned(Access.Wake) then
    Status := Access.Wake(Access.Context);
  RawWrite32(Access, Offset, Value);
  if WakeRequired and (Status = 0) and Assigned(Access.Release) then
    Access.Release(Access.Context);
end;

procedure Ath11kSelectStaticWindow(var Access: TAth11kRegisterAccess);
var
  UmacWindow, CeWindow: LongWord;
begin
  UmacWindow := (HalSeqWcssUmacOffset and Ath11kPciWindowValueMask) shr Ath11kPciWindowValueShift;
  CeWindow := (HalCeWfssCeRegisterBase and Ath11kPciWindowValueMask) shr Ath11kPciWindowValueShift;
  Access.WriteBar(Access.Context, Ath11kPciWindowRegisterAddress,
    Ath11kPciWindowEnableBit or (UmacWindow shl 12) or (CeWindow shl 6));
end;

procedure RestoreWindow(var Access: TAth11kRegisterAccess);
begin
  Access.WriteBar(Access.Context, Ath11kPciWindowRegisterAddress, Ath11kPciWindowEnableBit or Access.RegisterWindow);
  Access.ReadBar(Access.Context, Ath11kPciWindowRegisterAddress);
end;

procedure SocGlobalReset(var Access: TAth11kRegisterAccess);
var
  Value: LongWord;
begin
  Value := Ath11kRead32(Access, PcieSocGlobalReset) or PcieSocGlobalResetValue;
  Ath11kWrite32(Access, PcieSocGlobalReset, Value);
  Ath11kRead32(Access, PcieSocGlobalReset);
  Access.Delay(Access.Context, 10);
  Value := Value and not LongWord(PcieSocGlobalResetValue);
  Ath11kWrite32(Access, PcieSocGlobalReset, Value);
  Ath11kRead32(Access, PcieSocGlobalReset);
  Access.Delay(Access.Context, 10);
  Ath11kRead32(Access, PcieSocGlobalReset);
  RestoreWindow(Access);
end;

procedure ClearDebugRegisters(var Access: TAth11kRegisterAccess);
begin
  Ath11kRead32(Access, PcieQ6CookieAddress);
  Ath11kRead32(Access, WlaonWarmSoftwareEntry);
  Access.Delay(Access.Context, 10);
  Ath11kWrite32(Access, WlaonWarmSoftwareEntry, 0);
  Access.Delay(Access.Context, 10);
  Ath11kRead32(Access, WlaonWarmSoftwareEntry);
  Ath11kRead32(Access, WlaonSocResetCause);
end;

function SetLinkRegister(var Access: TAth11kRegisterAccess; Offset, Value, Mask: LongWord): Integer;
var
  Current: LongWord;
  Attempt: Integer;
begin
  Current := Ath11kRead32(Access, Offset);
  if (Current and Mask) = Value then
    Exit(0);
  for Attempt := 1 to 10 do
  begin
    Ath11kWrite32(Access, Offset, (Current and not Mask) or Value);
    Current := Ath11kRead32(Access, Offset);
    if (Current and Mask) = Value then
      Exit(0);
    Access.Delay(Access.Context, 2);
  end;
  Result := Ath11kTimedOut;
end;

procedure FixL1ss(var Access: TAth11kRegisterAccess);
var
  Base: LongWord;
begin
  if SetLinkRegister(Access, Access.Registers^.PcieQserdesSysclkEnSel, PcieQserdesSysclkEnableSelectValue,
    PcieQserdesSysclkEnableSelectMask) <> 0 then
    Exit;
  Base := Access.Registers^.PciePcsOscDtctConfigBase;
  if SetLinkRegister(Access, Base, PciePcsOscillatorDetectConfig1Value, PciePcsOscillatorDetectConfigMask) <> 0 then
    Exit;
  if SetLinkRegister(Access, Base + $4, PciePcsOscillatorDetectConfig2Value,
    PciePcsOscillatorDetectConfigMask) <> 0 then
    Exit;
  SetLinkRegister(Access, Base + $C, PciePcsOscillatorDetectConfig4Value, PciePcsOscillatorDetectConfigMask);
end;

procedure EnableLtssm(var Access: TAth11kRegisterAccess);
var
  Value: LongWord;
  Attempt: Integer;
begin
  Value := Ath11kRead32(Access, PciePcieParfLtssm);
  Attempt := 0;
  while (Value <> ParmLtssmValue) and (Attempt < 5) do
  begin
    if Value = $FFFFFFFF then
      Access.Delay(Access.Context, 5);
    Ath11kWrite32(Access, PciePcieParfLtssm, ParmLtssmValue);
    Value := Ath11kRead32(Access, PciePcieParfLtssm);
    Inc(Attempt);
  end;
  Value := Ath11kRead32(Access, GccPcieHotReset) or GccPcieHotResetValue;
  Ath11kWrite32(Access, GccPcieHotReset, Value);
  Ath11kRead32(Access, GccPcieHotReset);
  Access.Delay(Access.Context, 5);
end;

procedure Ath11kSoftwareReset(var Access: TAth11kRegisterAccess; PowerOn: Boolean);
var
  Value: LongWord;
begin
  Access.Delay(Access.Context, 100);
  if PowerOn then
  begin
    EnableLtssm(Access);
    Ath11kWrite32(Access, PciePcieInterruptAllClear, PcieInterruptClearAll);
    Value := Ath11kRead32(Access, WlaonQfpromPowerControl) and not LongWord(QfpromPowerControlVdd4BlowMask);
    Ath11kWrite32(Access, WlaonQfpromPowerControl, Value);
    if Access.Parameters^.FixL1ss then
      FixL1ss(Access);
  end;
  { ath11k_mhi_clear_vector. }
  Ath11kWrite32(Access, PcieTransmitVectorDoorbell, 0);
  Ath11kWrite32(Access, PcieTransmitVectorStatus, 0);
  Ath11kWrite32(Access, PcieReceiveVectorDoorbell, 0);
  Ath11kWrite32(Access, PcieReceiveVectorStatus, 0);
  ClearDebugRegisters(Access);
  SocGlobalReset(Access);
  { ath11k_mhi_set_mhictrl_reset. }
  Ath11kRead32(Access, Ath11kMhiStatus);
  Ath11kWrite32(Access, Ath11kMhiControl, Ath11kMhiControlResetMask);
  Access.Delay(Access.Context, 10);
end;

procedure Ath11kForceWake(var Access: TAth11kRegisterAccess);
begin
  Ath11kWrite32(Access, PcieSocWakeLocal, 1);
  Access.Delay(Access.Context, 5);
end;

procedure SetChannel(var Item: TMhiChannelConfiguration; Number, Elements, Direction, Mask: LongWord);
begin
  Item.Number := Number;
  Item.Elements := Elements;
  Item.EventRing := 1;
  Item.Direction := Direction;
  Item.ExecutionMask := Mask;
  Item.PollConfiguration := 0;
  Item.Doorbell := MhiDoorbellBurstDisable;
end;

function Ath11kMhiConfiguration(HardwareRevision: LongWord; out Configuration: TMhiControllerConfiguration): Boolean;
var
  Elements, Mask: LongWord;
begin
  ZeroMemory(@Configuration, SizeOf(Configuration));
  case HardwareRevision of
    Ath11kHardwareQcn9074Hw10:
      begin
        Configuration.MaximumChannels := 30;
        Configuration.TimeoutMs := 10000;
        Configuration.BufferLength := 0;
        Elements := 32;
        Mask := $14;
      end;
    Ath11kHardwareQca6390Hw20, Ath11kHardwareWcn6855Hw20, Ath11kHardwareWcn6855Hw21, Ath11kHardwareQca2066Hw21,
    Ath11kHardwareQca6698aqHw21:
      begin
        Configuration.MaximumChannels := 128;
        Configuration.TimeoutMs := 2000;
        Configuration.BufferLength := 8192;
        Elements := 64;
        Mask := $4;
      end;
  else
    Exit(False);
  end;
  Configuration.ChannelCount := 2;
  SetChannel(Configuration.Channels[0], Ath11kIpcrOutbound, Elements, MhiChannelOutbound, Mask);
  SetChannel(Configuration.Channels[1], Ath11kIpcrInbound, Elements, MhiChannelInbound, Mask);
  Configuration.EventCount := 2;
  Configuration.Events[0].Elements := 32;
  Configuration.Events[0].ModerationMs := 0;
  Configuration.Events[0].Vector := 1;
  Configuration.Events[0].Mode := MhiDoorbellBurstDisable;
  Configuration.Events[0].DataType := MhiEventRingControl;
  Configuration.Events[1].Elements := 256;
  Configuration.Events[1].ModerationMs := 1;
  Configuration.Events[1].Vector := 2;
  Configuration.Events[1].Mode := MhiDoorbellBurstDisable;
  Configuration.Events[1].DataType := MhiEventRingData;
  Result := True;
end;

procedure Ath11kPrepareMhiController(var Controller: TMhiController; DmaMask: QWord; Firmware: PByte;
  FirmwareSize: PtrUInt);
begin
  Controller.FirmwareData := Firmware;
  Controller.FirmwareSize := FirmwareSize;
  Controller.IovaStart := 0;
  Controller.IovaStop := DmaMask;
  Controller.RddmSize := Ath11kRddmDumpSize;
  Controller.SblSize := Ath11kSblSize;
  Controller.SegmentLength := Ath11kSblSize;
  Controller.FbcDownload := True;
  Controller.TimeoutMs := Ath11kMhiTimeoutDefaultMs;
end;

end.
