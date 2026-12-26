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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}
{
  The rtsx-pci driver on the host (make rtsx-pci-replay-test):

    the PCR against Linux: for every device of rtsx_pci_ids, with the
      model's registers zero and patterned, the scenario of
      linux/harness.c (init_chip, the slot powered, the clock switched
      from 400 kHz to 208 MHz, the voltage switched, the ping-pong
      buffer, the PHY, the pull tables, the LEDs, the card taken out
      and put back, the over-current protection, runtime idle and run,
      suspend and resume, runtime suspend) run on RtsxPci.Pcr over
      RtsxReaderModel; the log must be Linux's own (expected/, made by
      make rtsx-pci-replay-golden from Linux 7.3.7's code), line by line
    the SD host against Linux: for every device, rtsx_pci_sdmmc.c's
      host set up and driven as the MMC core drives it bringing a card
      to SDR104 and moving blocks (linux/harness-sdmmc.c), on
      RtsxPci.Sdmmc over the model's echoing card (EchoCard); the log
      must be Linux's (expected/sdmmc-*.log)
    the SD host and the MMC core on a modelled card (RtsxPci.Sdmmc,
      Drivers.Mmc.*, Driver.MmcCard) as RtsxPci.Driver runs them, see
      RtsxSdStackTest
}
program RtsxPciReplayTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  TestChecks,
  Driver.Objects,
  Driver.Bus,
  Driver.PciBus,
  Driver.PciModel,
  Driver.Manifest,
  Relay.PciPolicy,
  RtsxReaderModel,
  RtsxPci.Registers,
  RtsxPci.Pcr,
  RtsxPci.Chips,
  RtsxPci.Sdmmc,
  Drivers.Mmc.Host,
  RtsxSdStackTest;

type
  { The scenario's hooks: delays and the slots' card events, logged. }
  THooks = class
    Model: TRtsxReaderModel;
    procedure Delay(Microseconds: LongWord);
    procedure SdEvent;
    procedure MsEvent;
  end;

procedure THooks.Delay(Microseconds: LongWord);
begin
  Model.Line('D ' + IntToStr(Microseconds));
end;

procedure THooks.SdEvent;
begin
  Model.Line('EVENT sd');
end;

procedure THooks.MsEvent;
begin
  Model.Line('EVENT ms');
end;

var
  ExpectedDirectory: string = 'tools/RtsxPciReplayTest/expected';
  { Only this device (hex; "" all). }
  OnlyDevice: string = '';
  OutputDirectory: string = 'build/tools/rtsx-pci-replay';

{ The manifest's configuration rights, as the driver service gives them. }
procedure ApplyManifestPolicy(Model: TPciModelBus);
var
  Manifest: TDriverManifest;
  Entry: TAbiDriverServicePciPolicy;
begin
  Manifest := LoadDriverManifest('userland/lib/drivers/rtsx-pci/driver.toml');
  Entry := ManifestToPciPolicy(Manifest);
  LoadPciWritePolicy(Model.Policy, Entry);
end;

function BoolText(Value: Boolean): string;
begin
  Result := IntToStr(Ord(Value));
end;

procedure State(Model: TRtsxReaderModel; Pcr: TRtsxPcr);
begin
  Model.Line(Format('STATE ic_version=%d flags=%s extra_caps=%s num_slots=%d card_drive_sel=%s ' +
    'sd30_drive_sel_1v8=%s sd30_drive_sel_3v3=%s aspm_en=%s aspm_mode=%d aspm_enabled=%s ' +
    'tx_initial_phase=%s rx_initial_phase=%s rtd3_en=%d card_exist=%s bier=%s',
    [Pcr.IcVersion, LowHex(Pcr.Flags, 1), LowHex(Pcr.ExtraCaps, 1), Pcr.NumSlots, LowHex(Pcr.CardDriveSelect, 2),
    LowHex(Pcr.Sd30DriveSel1v8, 2), LowHex(Pcr.Sd30DriveSel3v3, 2), LowHex(Pcr.AspmEn, 2), Ord(Pcr.AspmMode),
    BoolText(Pcr.AspmEnabled), LowHex(Pcr.TxInitialPhase, 6), LowHex(Pcr.RxInitialPhase, 6), Pcr.Rtd3En,
    LowHex(Pcr.CardsPresent, 1), LowHex(Pcr.Bier, 8)]));
  with Pcr.Option do
    Model.Line(Format('OPTION dev_flags=%s force_clkreq_0=%s ltr_en=%s ltr_enabled=%s ltr_active=%s ' +
      'ltr_active_latency=%s ltr_idle_latency=%s ltr_l1off_latency=%s l1_snooze_delay=%d ' +
      'ltr_l1off_sspwrgate=%s ltr_l1off_snooze_sspwrgate=%s ocp_en=%s sd_400mA_ocp_thd=%s ' +
      'sd_800mA_ocp_thd=%s sd_cd_reverse_en=%d sd_wp_reverse_en=%d interrupt_en=%s ocp_glitch=%s ' +
      'reg_pm_ctrl3=%s ocp_stat=%s ocp_stat2=%s ovp_stat=%s dma_error_count=%d',
      [LowHex(DevFlags, 1), BoolText(ForceClkreq0), BoolText(LtrEn), BoolText(LtrEnabled), BoolText(LtrActive),
      LowHex(LtrActiveLatency, 1), LowHex(LtrIdleLatency, 1), LowHex(LtrL1offLatency, 1), L1SnoozeDelay,
      LowHex(LtrL1offSspwrgate, 2), LowHex(LtrL1offSnoozeSspwrgate, 2), BoolText(OcpEn), LowHex(Sd400mAOcpThd, 2),
      LowHex(Sd800mAOcpThd, 2), SdCdReverseEn, SdWpReverseEn, LowHex(Pcr.HwParam.InterruptEn, 8),
      LowHex(Pcr.HwParam.OcpGlitch, 2), LowHex(Pcr.RegPmCtrl3, 4), LowHex(Pcr.OcpStat, 2),
      LowHex(Pcr.OcpStat2, 2), LowHex(Pcr.OvpStat, 2), Pcr.DmaErrorCount]));
end;

procedure Step(Model: TRtsxReaderModel; const Name: string);
begin
  Model.Line('STEP ' + Name);
end;

procedure Outcome(Model: TRtsxReaderModel; const Name: string; Value: LongInt);
begin
  Model.Line(Format('RESULT %s = %d', [Name, Value]));
end;

procedure CardChange(Model: TRtsxReaderModel; Pcr: TRtsxPcr; Exist, Interrupt: LongWord);
begin
  Model.SetPresence(Exist, Interrupt);
  if Model.RaiseIfPending then
    Pcr.ServiceInterrupt;
  Pcr.RunCardDetect;
end;

{ linux/harness.c's run. }
procedure RunScenario(Model: TRtsxReaderModel; Pcr: TRtsxPcr; Hooks: THooks);
const
  Clocks: array[0..4] of LongWord = (400000, 25000000, 50000000, 100000000, 208000000);
  Depths: array[0..4] of Byte = (RtsxSscDepth500k, RtsxSscDepth500k, RtsxSscDepth1m, RtsxSscDepth2m,
    RtsxSscDepth2m);
  Initial: array[0..4] of Boolean = (True, False, False, False, False);
  DoubleClock: array[0..4] of Boolean = (True, True, True, False, False);
  Vpclk: array[0..4] of Boolean = (False, False, False, True, True);
var
  Buffer: array[0..15] of Byte;
  Index: LongInt;
  Text: string;
  Value: Byte;
  PhyValue: Word;
begin
  Step(Model, 'init_chip');
  Outcome(Model, 'init_chip', Pcr.InitChip(RtsxInitParamsOf(Pcr.DeviceId)));
  State(Model, Pcr);
  if Pcr.NumSlots > 0 then
    Pcr.SdCardEvent := @Hooks.SdEvent;
  if Pcr.NumSlots > 1 then
    Pcr.MsCardEvent := @Hooks.MsEvent;

  Step(Model, 'start_run');
  Pcr.StartRun;

  Step(Model, 'exclusive_check');
  Outcome(Model, 'sd', Pcr.CardExclusiveCheck(RtsxSdCard));
  Outcome(Model, 'ms', Pcr.CardExclusiveCheck(RtsxMsCard));

  Step(Model, 'sd_power_on');
  Outcome(Model, 'pull_enable', Pcr.CardPullCtlEnable(RtsxSdCard));
  Outcome(Model, 'power_on', Pcr.CardPowerOn(RtsxSdCard));

  Step(Model, 'switch_clock');
  for Index := 0 to High(Clocks) do
    Outcome(Model, 'switch_clock', Pcr.SwitchClock(Clocks[Index], Depths[Index], Initial[Index],
      DoubleClock[Index], Vpclk[Index]));

  Step(Model, 'switch_voltage');
  Outcome(Model, '1v8', Pcr.SwitchOutputVoltage(Output1v8));
  Outcome(Model, '3v3', Pcr.SwitchOutputVoltage(Output3v3));

  Step(Model, 'ppbuf');
  for Index := 0 to 15 do
    Buffer[Index] := Byte(Index * 17 + 1);
  Outcome(Model, 'write_ppbuf', Pcr.WritePpbuf(@Buffer[0], 16));
  Outcome(Model, 'read_ppbuf', Pcr.ReadPpbuf(@Buffer[0], 16));
  Text := '';
  for Index := 0 to 15 do
  begin
    Text := Text + LowHex(Buffer[Index], 2);
    if Index < 15 then
      Text := Text + ' ';
  end;
  Model.Line(Text);

  Step(Model, 'phy');
  Outcome(Model, 'write_phy', Pcr.WritePhyRegister($1E, $BEEF));
  PhyValue := 0;
  Outcome(Model, 'read_phy', Pcr.ReadPhyRegister($1E, PhyValue));
  Model.Line('PHY ' + LowHex(PhyValue, 4));

  Step(Model, 'sd_power_off');
  Outcome(Model, 'power_off', Pcr.CardPowerOff(RtsxSdCard));
  Outcome(Model, 'pull_disable', Pcr.CardPullCtlDisable(RtsxSdCard));

  Step(Model, 'ms_pull');
  if (Pcr.MsPullCtlEnableTbl <> nil) and (Pcr.MsPullCtlDisableTbl <> nil) then
  begin
    Outcome(Model, 'pull_enable', Pcr.CardPullCtlEnable(RtsxMsCard));
    Outcome(Model, 'pull_disable', Pcr.CardPullCtlDisable(RtsxMsCard));
  end;

  Step(Model, 'leds');
  if Assigned(Pcr.Ops.TurnOnLed) then
    Outcome(Model, 'turn_on_led', Pcr.Ops.TurnOnLed(Pcr));
  if Assigned(Pcr.Ops.TurnOffLed) then
    Outcome(Model, 'turn_off_led', Pcr.Ops.TurnOffLed(Pcr));
  if Assigned(Pcr.Ops.EnableAutoBlink) then
    Outcome(Model, 'enable_auto_blink', Pcr.Ops.EnableAutoBlink(Pcr));
  if Assigned(Pcr.Ops.DisableAutoBlink) then
    Outcome(Model, 'disable_auto_blink', Pcr.Ops.DisableAutoBlink(Pcr));

  Step(Model, 'card_removed');
  CardChange(Model, Pcr, 0, SdInt);
  Model.Line('CARD_EXIST ' + LowHex(Pcr.CardsPresent, 1));
  Step(Model, 'card_inserted');
  CardChange(Model, Pcr, SdExist, SdInt);
  Model.Line('CARD_EXIST ' + LowHex(Pcr.CardsPresent, 1));
  Outcome(Model, 'card_exist', LongInt(Pcr.CardExistNow));

  Step(Model, 'ocp');
  Pcr.EnableOcp;
  Value := 0;
  Outcome(Model, 'get_ocpstat', Pcr.GetOcpstat(Value));
  Model.Line('OCPSTAT ' + LowHex(Value, 2));
  Model.Bipr := Model.Bipr or SdOcInt;
  if Model.RaiseIfPending then
    Pcr.ServiceInterrupt;
  Pcr.ClearOcpstat;
  Pcr.DisableOcp;

  Step(Model, 'complete_unfinished');
  Pcr.CompleteUnfinishedTransfer;

  Step(Model, 'idle');
  Pcr.RuntimeIdle;
  Step(Model, 'run_again');
  Pcr.StartRun;

  Step(Model, 'suspend');
  Pcr.PowerOff(HostEnterS3, False);
  Step(Model, 'resume');
  Outcome(Model, 'init_hw', Pcr.Resume);

  Step(Model, 'runtime_suspend');
  Pcr.PowerOff(HostEnterS3, True);
  Step(Model, 'end');
  State(Model, Pcr);
end;

function LineAt(Lines: TStringList; Index: LongInt): string;
begin
  if Index < Lines.Count then
    Result := Lines[Index]
  else
    Result := '(the end)';
end;

{ The model's log against Linux's (expected/NAME.log), line by line;
  the log kept in build/tools/rtsx-pci-replay. }
procedure CompareWithLinux(Model: TRtsxReaderModel; const Name: string);
var
  Expected: TStringList;
  Index: LongInt;
  Difference: LongInt;
begin
  ForceDirectories(OutputDirectory);
  Model.Trace.SaveToFile(OutputDirectory + '/' + Name + '.log');
  if not FileExists(ExpectedDirectory + '/' + Name + '.log') then
  begin
    Check(False, Name + ': ' + ExpectedDirectory + '/' + Name + '.log is there');
    Exit;
  end;
  Expected := TStringList.Create;
  try
    Expected.LoadFromFile(ExpectedDirectory + '/' + Name + '.log');
    Difference := -1;
    for Index := 0 to Expected.Count - 1 do
      if (Index >= Model.Trace.Count) or (Model.Trace[Index] <> Expected[Index]) then
      begin
        Difference := Index;
        Break;
      end;
    if (Difference < 0) and (Model.Trace.Count <> Expected.Count) then
      Difference := Expected.Count;
    if Difference >= 0 then
      WriteLn(Format('  %s line %d: Linux "%s", here "%s"', [Name, Difference + 1, LineAt(Expected, Difference),
        LineAt(Model.Trace, Difference)]));
    Check(Difference < 0, Format('%s: %d accesses as Linux 7.3.7''s (%d refused config writes)',
      [Name, Expected.Count, Model.RefusedWrites]));
  finally
    Expected.Free;
  end;
end;

procedure TestAgainstLinux(DeviceId: Word; Pattern: Boolean);
var
  Model: TRtsxReaderModel;
  Pcr: TRtsxPcr;
  Hooks: THooks;
  Name: string;
begin
  if Pattern then
    Name := LowerCase(IntToHex(DeviceId, 4)) + '-pattern'
  else
    Name := LowerCase(IntToHex(DeviceId, 4)) + '-zero';
  Model := TRtsxReaderModel.Create(DeviceId, Pattern);
  ApplyManifestPolicy(Model);
  Hooks := THooks.Create;
  Hooks.Model := Model;
  Pcr := TRtsxPcr.Create(Model);
  Pcr.OnDelay := @Hooks.Delay;
  try
    Check(Pcr.Probe(True) = 0, Name + ': probed');
    Model.Logging := True;
    RunScenario(Model, Pcr, Hooks);
    CompareWithLinux(Model, Name);
  finally
    Pcr.Free;
    Hooks.Free;
    Model.Free;
  end;
end;

procedure TestPcr;
var
  Index: LongInt;
begin
  for Index := 0 to High(RtsxPciDeviceIds) do
    if (OnlyDevice = '') or SameText(OnlyDevice, IntToHex(RtsxPciDeviceIds[Index], 4)) then
    begin
      TestAgainstLinux(RtsxPciDeviceIds[Index], False);
      TestAgainstLinux(RtsxPciDeviceIds[Index], True);
    end;
end;

{ --- The SD host against Linux ------------------------------------------------ }

{ errno of a command's error, as cmd->error. }
function ErrorNumber(Error: TMmcError): LongInt;
begin
  case Error of
    MmcErrorNone: Result := 0;
    MmcErrorTimedOut: Result := -110;
    MmcErrorIllegalSequence: Result := -84;
    MmcErrorIo: Result := -5;
    MmcErrorNoMedium: Result := -123;
  else
    Result := -22;
  end;
end;

type
  { harness-sdmmc.c's run on RtsxPci.Sdmmc. }
  TSdmmcScenario = class
    Model: TRtsxReaderModel;
    Host: TRtsxSdmmcHost;
    Data: array[0..524287] of Byte;
    procedure SetIos(Power: TRtsxSdPowerState; Clock: LongWord; Width: TMmcBusWidth; Timing: TMmcTiming);
    procedure PowerUp(Clock: LongWord);
    procedure Request(Opcode: Byte; Argument: LongWord; ResponseType: TMmcResponseType; Blocks, BlockSize: LongWord;
      IsRead: Boolean);
    procedure Run;
  end;

procedure TSdmmcScenario.SetIos(Power: TRtsxSdPowerState; Clock: LongWord; Width: TMmcBusWidth; Timing: TMmcTiming);
begin
  { The core's ios as mmc_set_ios leaves it, then the host's set_ios. }
  if Power = RtsxSdPowerOff then
    Host.Mmc^.Ios.PowerMode := MmcPowerModeOff
  else
    Host.Mmc^.Ios.PowerMode := MmcPowerModeOn;
  Host.Mmc^.Ios.ClockHertz := Clock;
  Host.Mmc^.Ios.BusWidth := Width;
  Host.Mmc^.Ios.Timing := Timing;
  Host.ApplyIos(Power, Clock, Width, Timing);
end;

procedure TSdmmcScenario.PowerUp(Clock: LongWord);
begin
  SetIos(RtsxSdPowerUp, Host.Mmc^.Ios.ClockHertz, MmcBusWidth1, MmcTimingLegacy);
  Host.Mmc^.Signal180 := False;
  Outcome(Model, 'switch_voltage', Host.SwitchVoltage(False));
  SetIos(RtsxSdPowerOn, Clock, MmcBusWidth1, MmcTimingLegacy);
end;

procedure TSdmmcScenario.Request(Opcode: Byte; Argument: LongWord; ResponseType: TMmcResponseType;
  Blocks, BlockSize: LongWord; IsRead: Boolean);
var
  Command: TMmcCommand;
  Transfer: TMmcData;
  Index: LongInt;
  Linux: array[0..16] of Byte;
  Words: array[0..3] of LongWord;
begin
  Command := Default(TMmcCommand);
  Command.Opcode := Opcode;
  Command.Argument := Argument;
  Command.ResponseType := ResponseType;
  if Blocks > 0 then
  begin
    for Index := 0 to LongInt(Blocks * BlockSize) - 1 do
      Data[Index] := Byte(Index * 3 + Opcode);
    Transfer.IsRead := IsRead;
    Transfer.BlockCount := Blocks;
    Transfer.BlockSize := BlockSize;
    Transfer.Buffer := @Data[0];
    Command.Data := @Transfer;
  end;
  Host.Request(Command);
  { The response in Linux's words: an R2's bytes 1-15 and a dummy CRC
    byte 01 as four big-endian words. }
  Words[0] := Command.Response[0];
  Words[1] := 0;
  Words[2] := 0;
  Words[3] := 0;
  if (ResponseType = MmcResponseR2) and (Command.Error = MmcErrorNone) then
  begin
    for Index := 1 to 15 do
      Linux[Index] := (Command.Response[(15 - Index) div 4] shr (8 * ((15 - Index) mod 4))) and $FF;
    Linux[16] := 1;
    for Index := 0 to 3 do
      Words[Index] := (LongWord(Linux[1 + Index * 4]) shl 24) or (LongWord(Linux[2 + Index * 4]) shl 16) or
        (LongWord(Linux[3 + Index * 4]) shl 8) or Linux[4 + Index * 4];
  end;
  Model.Line(Format('REQ %d err=%d resp=%s %s %s %s stop_err=0', [Opcode, ErrorNumber(Command.Error),
    LowHex(Words[0], 8), LowHex(Words[1], 8), LowHex(Words[2], 8), LowHex(Words[3], 8)]));
end;

function LinuxCaps(Caps: LongWord): LongWord;
begin
  { MMC_CAP_*: SD and MMC high speed are one capability here. }
  Result := Caps and (MmcCapFourBitData or MmcCapUhs);
  if (Caps and MmcCapSdHighSpeed) <> 0 then
    Result := Result or (1 shl 1) or (1 shl 2);
  if (Caps and MmcCapEightBitData) <> 0 then
    Result := Result or (1 shl 6);
end;

function LinuxCaps2(Caps: LongWord): LongWord;
begin
  { MMC_CAP2_FULL_PWR_CYCLE, _NO_WRITE_PROTECT, _NO_MMC. }
  Result := 0;
  if (Caps and MmcCapFullPowerCycle) <> 0 then
    Result := Result or (1 shl 2);
  if (Caps and MmcCapNoWriteProtect) <> 0 then
    Result := Result or (1 shl 18);
  if (Caps and MmcCapNoMmc) <> 0 then
    Result := Result or (1 shl 22);
end;

procedure TSdmmcScenario.Run;
var
  Index: LongInt;
  Mmc: PMmcHost;
begin
  Model.EchoCard := True;
  Model.Regs[PpbufBase2 and $3FFF] := $3F;
  for Index := 1 to 15 do
    Model.Regs[(PpbufBase2 and $3FFF) + LongWord(Index)] := Byte(Index * $11 + $05);
  Mmc := Host.Mmc;
  Model.Line(Format('HOST caps=%s caps2=%s f_min=%d f_max=%d ocr=%s current_330=%d current_180=%d max_req=%d',
    [LowHex(LinuxCaps(Mmc^.Capabilities), 1), LowHex(LinuxCaps2(Mmc^.Capabilities), 1), Mmc^.MinimumHertz,
    Mmc^.MaximumHertz, LowHex(Mmc^.OcrAvailable, 1), Mmc^.MaximumCurrent330, Mmc^.MaximumCurrent180,
    Mmc^.MaximumRequestBytes]));
  Step(Model, 'power_up');
  PowerUp(400000);
  Step(Model, 'identify');
  Request(0, 0, MmcResponseNone, 0, 0, False);
  Request(8, $1AA, MmcResponseR7, 0, 0, False);
  Request(55, 0, MmcResponseR1, 0, 0, False);
  Request(41, $51FF8000, MmcResponseR3, 0, 0, False);
  Request(11, 0, MmcResponseR1, 0, 0, False);
  Request(2, 0, MmcResponseR2, 0, 0, False);
  Request(3, 0, MmcResponseR6, 0, 0, False);
  Request(9, $12340000, MmcResponseR2, 0, 0, False);
  Request(7, $12340000, MmcResponseR1b, 0, 0, False);
  Step(Model, 'card_checks');
  Outcome(Model, 'get_ro', Host.GetReadOnly);
  Outcome(Model, 'get_cd', Ord(Host.GetCardDetect));
  Outcome(Model, 'card_busy', Ord(Host.CardBusy));
  Step(Model, 'short_data');
  Request(55, $12340000, MmcResponseR1, 0, 0, False);
  Request(51, 0, MmcResponseR1, 1, 8, True);
  Request(6, $00FFFFF1, MmcResponseR1, 1, 64, True);
  Step(Model, 'bus');
  Request(55, $12340000, MmcResponseR1, 0, 0, False);
  Request(6, 2, MmcResponseR1, 0, 0, False);
  SetIos(RtsxSdPowerOn, 400000, MmcBusWidth4, MmcTimingLegacy);
  Step(Model, 'voltage');
  Mmc^.Signal180 := True;
  Outcome(Model, 'switch_voltage', Host.SwitchVoltage(True));
  Outcome(Model, 'card_busy', Ord(Host.CardBusy));
  Step(Model, 'sdr104');
  SetIos(RtsxSdPowerOn, 208000000, MmcBusWidth4, MmcTimingUhsSdr104);
  Outcome(Model, 'execute_tuning', Host.ExecuteTuning(19));
  Step(Model, 'blocks');
  Request(17, 0, MmcResponseR1, 1, 512, True);
  Request(18, 8, MmcResponseR1, 4, 512, True);
  Request(24, 16, MmcResponseR1, 1, 512, False);
  Request(25, 24, MmcResponseR1, 4, 512, False);
  Request(13, $12340000, MmcResponseR1, 0, 0, False);
  Step(Model, 'sdr50');
  SetIos(RtsxSdPowerOn, 100000000, MmcBusWidth4, MmcTimingUhsSdr50);
  Outcome(Model, 'execute_tuning', Host.ExecuteTuning(19));
  Step(Model, 'ddr50');
  SetIos(RtsxSdPowerOn, 50000000, MmcBusWidth4, MmcTimingUhsDdr50);
  Outcome(Model, 'execute_tuning', Host.ExecuteTuning(19));
  Request(17, 4, MmcResponseR1, 1, 512, True);
  Step(Model, 'high_speed');
  SetIos(RtsxSdPowerOn, 50000000, MmcBusWidth4, MmcTimingSdHighSpeed);
  Request(18, 32, MmcResponseR1, 2, 512, True);
  Step(Model, 'power_off');
  SetIos(RtsxSdPowerOff, 0, MmcBusWidth1, MmcTimingLegacy);
  Step(Model, 'power_up_again');
  PowerUp(400000);
  Request(0, 0, MmcResponseNone, 0, 0, False);
  Step(Model, 'card_gone');
  Model.Bipr := Model.Bipr and not ModelSdExist;
  Request(13, $12340000, MmcResponseR1, 0, 0, False);
  Outcome(Model, 'get_cd', Ord(Host.GetCardDetect));
  Step(Model, 'end');
end;

procedure TestSdmmcAgainstLinux(DeviceId: Word);
var
  Model: TRtsxReaderModel;
  Pcr: TRtsxPcr;
  Hooks: THooks;
  Scenario: TSdmmcScenario;
  Name: string;
begin
  Name := 'sdmmc-' + LowerCase(IntToHex(DeviceId, 4));
  Model := TRtsxReaderModel.Create(DeviceId, False);
  ApplyManifestPolicy(Model);
  Hooks := THooks.Create;
  Hooks.Model := Model;
  Pcr := TRtsxPcr.Create(Model);
  Pcr.OnDelay := @Hooks.Delay;
  Scenario := TSdmmcScenario.Create;
  Scenario.Model := Model;
  Scenario.Host := TRtsxSdmmcHost.Create(Pcr);
  try
    Check(Pcr.Probe(True) = 0, Name + ': probed');
    { The PCR's own start is the other replay's. }
    Check(Pcr.InitChip(RtsxInitParamsOf(Pcr.DeviceId)) = 0, Name + ': the chip set up');
    Check(Scenario.Host.Start = 0, Name + ': the host started');
    Model.Logging := True;
    Scenario.Run;
    CompareWithLinux(Model, Name);
  finally
    Scenario.Host.Free;
    Scenario.Free;
    Pcr.Free;
    Hooks.Free;
    Model.Free;
  end;
end;

procedure TestSdmmc;
var
  Index: LongInt;
begin
  for Index := 0 to High(RtsxPciDeviceIds) do
    if (OnlyDevice = '') or SameText(OnlyDevice, IntToHex(RtsxPciDeviceIds[Index], 4)) then
      TestSdmmcAgainstLinux(RtsxPciDeviceIds[Index]);
end;

begin
  if ParamCount >= 1 then
    ExpectedDirectory := ParamStr(1);
  if ParamCount >= 2 then
    OnlyDevice := ParamStr(2);
  TestPcr;
  TestSdmmc;
  if OnlyDevice = '' then
    TestSdStack;
  FinishChecks('rtsx-pci replay');
end.
