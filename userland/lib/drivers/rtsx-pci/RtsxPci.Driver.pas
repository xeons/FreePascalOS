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
  The Realtek PCI Express card reader in user mode (U5): Linux 7.3.7's
  drivers/misc/cardreader/rtsx_pcr.c with its chips (RtsxPci.Pcr,
  RtsxPci.Chips) and drivers/mmc/host/rtsx_pci_sdmmc.c (RtsxPci.Sdmmc)
  over the MMC/SD core built into libdriver; the card is a disk of the
  block class (Driver.MmcCard).

    starting (rtsx_pci_probe, then the SD cell's probe): the PCR
      probed (BAR, the reserved command and scatter buffer, MSI or the
      line), init_chip with the chip's init_params, the slot's host,
      and the card looked for (mmc_add_host's first rescan)
    the interrupt (rtsx_pci_isr): card changes leave the card detect
      work 200 ms later, its card_event the slot's card detect change
      (mmc_detect_change), here the card brought up or its going told
    the timers: that card detect work, and the reader's runtime idle
      (power saving, 200 ms after the slot's last use)
    stopping (rtsx_pci_sdmmc_drv_remove, rtsx_pci_remove): the slot
      ejected, the bus off, interrupts off at the PCR; for power,
      rtsx_pci_power_off at S3 (rtsx_pci_suspend)

  The memory stick cell (rtsx_pci_ms.c) is not driven: its slot's
  changes are only kept in card_exist.
}
unit RtsxPci.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Bus,
  Driver.PciBus,
  Driver.Objects,
  Driver.MmcCard,
  RtsxPci.Pcr,
  RtsxPci.Sdmmc;

type
  TRtsxPciDriver = class(TDriver)
  private
    FPci: TPciFunctionBus;
    FPcr: TRtsxPcr;
    FSlot: TRtsxSdmmcHost;
    FCard: TMmcBlockCard;
    FCardChangePending: Boolean;
    FDelayHook: TRtsxDelayHook;
    procedure SdCardEvent;
    procedure ServeCardChange;
  public
    destructor Destroy; override;
    function Name: string; override;
    function Version: string; override;
    function AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
      const RestartRecord: TBytes): LongInt; override;
    function StartDevice(out Classes: TClassDeviceList): LongInt; override;
    procedure StopDevice(Reason: LongWord); override;
    procedure StartRequest(const Request: TDriverRequest); override;
    procedure Cancel(RequestId: QWord); override;
    procedure InterruptFired(Interrupt: TDeviceInterrupt; Count: QWord); override;
    function NextTimer: QWord; override;
    procedure TimerDue(Now: QWord); override;
    function InterruptCount: LongInt; override;
    function InterruptAt(Index: LongInt): TDeviceInterrupt; override;
    procedure SurpriseRemoved; override;
    property Pcr: TRtsxPcr read FPcr;
    property Slot: TRtsxSdmmcHost read FSlot;
    property Card: TMmcBlockCard read FCard;
    { The PCR's delays (udelay, mdelay, msleep) through this when set
      before StartDevice (the host tests' clock); else slept. }
    property DelayHook: TRtsxDelayHook read FDelayHook write FDelayHook;
  end;

implementation

uses
  RtsxPci.Registers,
  RtsxPci.Chips;

destructor TRtsxPciDriver.Destroy;
begin
  FCard.Free;
  FSlot.Free;
  FPcr.Free;
  inherited Destroy;
end;

function TRtsxPciDriver.Name: string;
begin
  Result := 'rtsx-pci';
end;

function TRtsxPciDriver.Version: string;
begin
  Result := '1.0.0';
end;

function TRtsxPciDriver.AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
  const RestartRecord: TBytes): LongInt;
begin
  Result := inherited AddDevice(DeviceBus, Identifier, Generation, RestartRecord);
  if not (DeviceBus is TPciFunctionBus) then
    Exit(ErrorInvalidArgument);
  FPci := TPciFunctionBus(DeviceBus);
end;

function TRtsxPciDriver.StartDevice(out Classes: TClassDeviceList): LongInt;
var
  Status: LongInt;
begin
  Classes := Default(TClassDeviceList);
  FPcr := TRtsxPcr.Create(FPci);
  FPcr.OnDelay := FDelayHook;
  { msi_en: on by default (module parameter). }
  Status := FPcr.Probe(True);
  if Status < 0 then
  begin
    WriteLn(StdErr, 'rtsx-pci: the reader did not probe (', Status, ')');
    Exit(ErrorNoDevice);
  end;
  if not RtsxPciDeviceKnown(FPcr.DeviceId) then
    WriteLn(StdErr, Format('rtsx-pci: device %.4x is not in the table; set up as the RTS5209',
      [FPcr.DeviceId]));
  Status := FPcr.InitChip(RtsxInitParamsOf(FPcr.DeviceId));
  if Status < 0 then
  begin
    WriteLn(StdErr, 'rtsx-pci: init_chip failed (', Status, ')');
    Exit(ErrorIo);
  end;
  WriteLn(StdErr, Format('rtsx-pci: Realtek PCI-E Card Reader [%.4x:%.4x] (IC version %d)',
    [FPcr.VendorId, FPcr.DeviceId, FPcr.IcVersion]));
  FSlot := TRtsxSdmmcHost.Create(FPcr);
  Status := FSlot.Start;
  if Status < 0 then
  begin
    WriteLn(StdErr, 'rtsx-pci: the SD slot did not start (', Status, ')');
    Exit(ErrorOutOfMemory);
  end;
  FPcr.SdCardEvent := @SdCardEvent;
  FCard := TMmcBlockCard.Create(Self, FSlot.Mmc);
  { mmc_add_host: mmc_start_host's first rescan. }
  FCard.CardChanged;
  FPcr.MarkBusy;
  Classes.Count := 1;
  Classes.Classes[0] := DriverClassBlock;
  Result := ErrorNone;
end;

procedure TRtsxPciDriver.SdCardEvent;
begin
  { rtsx_pci_sdmmc_card_event: mmc_detect_change, the rescan after the
    card detect work. }
  FCardChangePending := True;
end;

procedure TRtsxPciDriver.ServeCardChange;
begin
  if not FCardChangePending or (FCard = nil) then
    Exit;
  FCardChangePending := False;
  FCard.CardChanged;
  if FCard.LastFailure <> '' then
    WriteLn(StdErr, 'rtsx-pci: the card did not come up: ', FCard.LastFailure);
  FPcr.MarkBusy;
end;

procedure TRtsxPciDriver.StopDevice(Reason: LongWord);
begin
  if FPcr = nil then
    Exit;
  if FSlot <> nil then
  begin
    if FCard <> nil then
      FCard.Stop;
    { rtsx_pci_sdmmc_drv_remove. }
    FSlot.Remove;
  end;
  FPcr.SdCardEvent := nil;
  if Reason = DriverStopPower then
    { rtsx_pci_suspend. }
    FPcr.PowerOff(HostEnterS3, False)
  else
    { rtsx_pci_remove: interrupts off at the PCR. }
    FPcr.Remove;
end;

procedure TRtsxPciDriver.SurpriseRemoved;
begin
  if FPcr <> nil then
    FPcr.RemovePci := True;
  if FSlot <> nil then
    FSlot.Remove;
  inherited SurpriseRemoved;
end;

procedure TRtsxPciDriver.StartRequest(const Request: TDriverRequest);
begin
  if (FCard = nil) or not FCard.Serve(Request) then
    Complete(Request, ErrorInvalidArgument, 0);
  if FPcr <> nil then
    FPcr.MarkBusy;
  ServeCardChange;
end;

procedure TRtsxPciDriver.Cancel(RequestId: QWord);
begin
  if FCard <> nil then
    FCard.Cancel(RequestId);
end;

procedure TRtsxPciDriver.InterruptFired(Interrupt: TDeviceInterrupt; Count: QWord);
begin
  if FPcr = nil then
    Exit;
  FPcr.Isr;
  if not FPcr.MsiEn then
    Interrupt.Acknowledge;
end;

function TRtsxPciDriver.NextTimer: QWord;
begin
  Result := 0;
  if FPcr = nil then
    Exit;
  if FCardChangePending then
    Exit(1);
  Result := FPcr.CardDetectDue;
  if (FPcr.IdleDue <> 0) and ((Result = 0) or (FPcr.IdleDue < Result)) then
    Result := FPcr.IdleDue;
end;

procedure TRtsxPciDriver.TimerDue(Now: QWord);
begin
  if FPcr = nil then
    Exit;
  if (FPcr.CardDetectDue <> 0) and (FPcr.CardDetectDue <= Now) then
    FPcr.RunCardDetect;
  ServeCardChange;
  if (FPcr.IdleDue <> 0) and (FPcr.IdleDue <= Now) then
    FPcr.RunIdle;
end;

function TRtsxPciDriver.InterruptCount: LongInt;
begin
  Result := 0;
  if (FPcr <> nil) and (FPcr.Interrupt <> nil) then
    Result := 1;
end;

function TRtsxPciDriver.InterruptAt(Index: LongInt): TDeviceInterrupt;
begin
  Result := nil;
  if FPcr <> nil then
    Result := FPcr.Interrupt;
end;

end.
