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
    the SD host and the MMC core on a modelled card (RtsxPci.Sdmmc,
      Drivers.Mmc.*, Driver.MmcCard), see TestSdStack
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
  RtsxPci.Chips;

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

procedure TestAgainstLinux(DeviceId: Word; Pattern: Boolean);
var
  Model: TRtsxReaderModel;
  Pcr: TRtsxPcr;
  Hooks: THooks;
  Name: string;
  Expected: TStringList;
  Index: LongInt;
  Difference: LongInt;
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
  Expected := TStringList.Create;
  try
    Check(Pcr.Probe(True) = 0, Name + ': probed');
    Model.Logging := True;
    RunScenario(Model, Pcr, Hooks);
    ForceDirectories(OutputDirectory);
    Model.Trace.SaveToFile(OutputDirectory + '/' + Name + '.log');
    if not FileExists(ExpectedDirectory + '/' + Name + '.log') then
    begin
      Check(False, Name + ': ' + ExpectedDirectory + '/' + Name + '.log is there');
      Exit;
    end;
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
  begin
    TestAgainstLinux(RtsxPciDeviceIds[Index], False);
    TestAgainstLinux(RtsxPciDeviceIds[Index], True);
  end;
end;

begin
  if ParamCount >= 1 then
    ExpectedDirectory := ParamStr(1);
  TestPcr;
  FinishChecks('rtsx-pci replay');
end.
