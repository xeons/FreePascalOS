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
  An SDHCI slot as an mmc host (Linux's sdhci.c's sdhci_ops): the mmc
  core's requests become the slot's commands (the response type as
  SDHCI's response and check bits), its bus settings the slot's power,
  clock, width and timing (sdhci_set_ios), the card detect and write
  protect switches its present state. The host's capabilities: 4-bit
  data, SD high speed where the controller says it has it (or clocks
  at 50 MHz without its bit, QuirkNoHighSpeedBit), non-removable
  without card detect; f_max the base clock, the largest request the
  bounce buffer.
}
unit Drivers.Sdhci.MmcOperations;

{$mode objfpc}

interface

uses
  Drivers.Mmc.Host,
  Drivers.Sdhci.Host;

{ After InitializeHost: Mmc's operations and limits for the slot
  (InitializeMmcHost is the caller's). }
procedure SetUpSdhciMmcHost(Sdhci: PSdhciHost; Mmc: PMmcHost);

implementation

uses
  Drivers.Sdhci.Registers;

function ResponseFlags(ResponseType: TMmcResponseType): Word;
begin
  case ResponseType of
    MmcResponseR1, MmcResponseR6, MmcResponseR7:
      Result := CommandResponse48 or CommandCrcCheck or CommandIndexCheck;
    MmcResponseR1b:
      Result := CommandResponse48Busy or CommandCrcCheck or CommandIndexCheck;
    MmcResponseR2:
      Result := CommandResponse136 or CommandCrcCheck;
    MmcResponseR3:
      Result := CommandResponse48;
  else
    Result := CommandResponseNone;
  end;
end;

function SdhciRequest(Context: Pointer; var Command: TMmcCommand): Boolean;
var
  Host: PSdhciHost;
  Index: Integer;
begin
  Host := PSdhciHost(Context);
  if Command.Data <> nil then
    Result := RunDataCommand(Host, Command.Opcode, Command.Argument, Command.Data^.IsRead, Command.Data^.BlockCount,
      Command.Data^.BlockSize, Command.Data^.Buffer)
  else
    Result := RunCommand(Host, Command.Opcode, Command.Argument, ResponseFlags(Command.ResponseType));
  for Index := 0 to 3 do
    Command.Response[Index] := Host^.Response[Index];
end;

function SdhciSetIos(Context: Pointer; constref Previous, Wanted: TMmcIos; out ActualHertz: LongWord): Boolean;
var
  Host: PSdhciHost;
begin
  Host := PSdhciHost(Context);
  Result := True;
  if Wanted.PowerMode = MmcPowerModeOff then
  begin
    PowerDownCard(Host);
    ActualHertz := 0;
    Exit;
  end;
  if Previous.PowerMode = MmcPowerModeOff then
  begin
    { Bus power, 3.3 V signalling, one bit, legacy timing, the
      identification clock. }
    Result := PowerUpCard(Host);
    if Result and (Wanted.ClockHertz <> MmcIdentificationHertz) then
      Result := SetCardClock(Host, Wanted.ClockHertz);
    if Result and (Wanted.BusWidth = MmcBusWidth4) then
      SetFourBitBus(Host, True);
    if Result and (Wanted.Timing = MmcTimingSdHighSpeed) then
      SetHighSpeedTiming(Host, True);
    ActualHertz := Host^.ClockHertz;
    Exit;
  end;
  if Wanted.BusWidth <> Previous.BusWidth then
    SetFourBitBus(Host, Wanted.BusWidth = MmcBusWidth4);
  if Wanted.Timing <> Previous.Timing then
    SetHighSpeedTiming(Host, Wanted.Timing = MmcTimingSdHighSpeed);
  if Wanted.ClockHertz <> Previous.ClockHertz then
    Result := SetCardClock(Host, Wanted.ClockHertz);
  ActualHertz := Host^.ClockHertz;
end;

function SdhciCardDetect(Context: Pointer): Boolean;
begin
  Result := CardIsInserted(PSdhciHost(Context));
end;

function SdhciReadOnly(Context: Pointer): Boolean;
begin
  Result := CardIsWriteProtected(PSdhciHost(Context));
end;

procedure SetUpSdhciMmcHost(Sdhci: PSdhciHost; Mmc: PMmcHost);
begin
  Mmc^.Operations.Request := @SdhciRequest;
  Mmc^.Operations.SetIos := @SdhciSetIos;
  Mmc^.Operations.CardDetect := @SdhciCardDetect;
  Mmc^.Operations.ReadOnly := @SdhciReadOnly;
  Mmc^.Context := Sdhci;
  Mmc^.Capabilities := MmcCapFourBitData;
  if ((Sdhci^.Capabilities and CapabilityHighSpeed) <> 0) or ((Sdhci^.Quirks.Flags and QuirkNoHighSpeedBit) <> 0) then
    Mmc^.Capabilities := Mmc^.Capabilities or MmcCapSdHighSpeed;
  if (Sdhci^.Quirks.Flags and QuirkBrokenCardDetect) <> 0 then
    Mmc^.Capabilities := Mmc^.Capabilities or MmcCapNonRemovable;
  Mmc^.MaximumHertz := Sdhci^.BaseClockHertz;
  Mmc^.MaximumRequestBytes := SdhciBounceBytes;
end;

end.
