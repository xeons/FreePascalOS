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
  A modelled SDIO card behind a modelled MMC host (the host's Request
  and SetIos), for the SDIO core's test and brcmfmac's: CMD0, CMD5
  (the OCR with the function count, busy until the second CMD5 with
  voltages), CMD8 (no answer: an SDIO-only card), CMD3, CMD7, CMD52
  and CMD53 as the SDIO specification has them. Function 0 is the
  CCCR (0x00-0xFF), the FBRs (0x100 per function) and the CIS area
  (0x1000 on); the other functions' spaces are a subclass's
  (ReadFunction, WriteFunction). Every CMD52 and CMD53 is logged
  ("52 W f0 00006=08", "53 R f1 08000 inc block 3x64").
}
unit SdioCardModel;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Drivers.Mmc.Host;

type
  TSdioCardModel = class
  public
    Host: TMmcHost;
    Log: TStringList;
    Function0: array[0..$1FFFF] of Byte;
    FunctionCount: Integer;
    { What the card answers to CMD5 (the voltage window). }
    VoltageWindow: LongWord;
    Rca: Word;
    Selected: Boolean;
    OperatingConditionCalls: Integer;
    { The bus as SetIos last set it. }
    ClockHertz: LongWord;
    BusWidth: TMmcBusWidth;
    Timing: TMmcTiming;
    LogDirect: Boolean;
    constructor Create(Functions: Integer);
    destructor Destroy; override;
    { A function's byte (Fn 1..7). }
    function ReadFunction(Fn: Integer; Address: LongWord): Byte; virtual;
    procedure WriteFunction(Fn: Integer; Address: LongWord; Value: Byte); virtual;
    { CMD53 on function Fn; the default moves bytes one at a time. }
    procedure TransferFunction(Fn: Integer; Address: LongWord; Increment, Write: Boolean; Buffer: PByte;
      Count: LongWord); virtual;
    procedure WriteCis(Address: LongWord; const Bytes: array of Byte);
    function HandleRequest(var Command: TMmcCommand): Boolean;
  end;

implementation

uses
  SysUtils;

function ModelRequest(Context: Pointer; var Command: TMmcCommand): Boolean;
begin
  Result := TSdioCardModel(Context).HandleRequest(Command);
end;

function ModelSetIos(Context: Pointer; constref Previous, Wanted: TMmcIos; out ActualHertz: LongWord): Boolean;
var
  Model: TSdioCardModel;
begin
  Model := TSdioCardModel(Context);
  Model.ClockHertz := Wanted.ClockHertz;
  Model.BusWidth := Wanted.BusWidth;
  Model.Timing := Wanted.Timing;
  ActualHertz := Wanted.ClockHertz;
  Result := True;
end;

function ModelCardDetect(Context: Pointer): Boolean;
begin
  Result := True;
end;

constructor TSdioCardModel.Create(Functions: Integer);
begin
  inherited Create;
  Log := TStringList.Create;
  FunctionCount := Functions;
  VoltageWindow := $FF8000;
  Rca := $0001;
  FillChar(Function0, SizeOf(Function0), 0);
  InitializeMmcHost(@Host);
  Host.Operations.Request := @ModelRequest;
  Host.Operations.SetIos := @ModelSetIos;
  Host.Operations.CardDetect := @ModelCardDetect;
  Host.Operations.ReadOnly := nil;
  Host.Operations.HardwareReset := nil;
  Host.Operations.SwitchSignalVoltage := nil;
  Host.Operations.CardBusy := nil;
  Host.Operations.ExecuteTuning := nil;
  Host.Context := Self;
  Host.Capabilities := MmcCapFourBitData or MmcCapSdHighSpeed or MmcCapNonRemovable;
  Host.MaximumHertz := 100000000;
  Host.MinimumHertz := 100000000 div 2046;
  Host.OcrAvailable := MmcVdd32To33 or MmcVdd33To34;
  Host.MaximumRequestBytes := 524288;
  Host.MaximumBlockBytes := 512;
  Host.MaximumBlockCount := 65535;
  Host.LightTrigger[0] := #0;
  LogDirect := True;
end;

destructor TSdioCardModel.Destroy;
begin
  Log.Free;
  inherited Destroy;
end;

function TSdioCardModel.ReadFunction(Fn: Integer; Address: LongWord): Byte;
begin
  Result := 0;
end;

procedure TSdioCardModel.WriteFunction(Fn: Integer; Address: LongWord; Value: Byte);
begin
end;

procedure TSdioCardModel.TransferFunction(Fn: Integer; Address: LongWord; Increment, Write: Boolean; Buffer: PByte;
  Count: LongWord);
var
  Index: LongWord;
  Where: LongWord;
begin
  if Count > 0 then
    for Index := 0 to Count - 1 do
    begin
      if Increment then
        Where := Address + Index
      else
        Where := Address;
      if Fn = 0 then
      begin
        if Write then
          Function0[Where and $1FFFF] := Buffer[Index]
        else
          Buffer[Index] := Function0[Where and $1FFFF];
      end
      else if Write then
        WriteFunction(Fn, Where, Buffer[Index])
      else
        Buffer[Index] := ReadFunction(Fn, Where);
    end;
end;

procedure TSdioCardModel.WriteCis(Address: LongWord; const Bytes: array of Byte);
var
  Index: Integer;
begin
  for Index := 0 to High(Bytes) do
    Function0[Address + LongWord(Index)] := Bytes[Index];
end;

function TSdioCardModel.HandleRequest(var Command: TMmcCommand): Boolean;
var
  Write: Boolean;
  Fn: Integer;
  Address: LongWord;
  Value: Byte;
  ReadBack: Boolean;
  Count: LongWord;
  BlockMode: Boolean;
  Increment: Boolean;
begin
  Result := True;
  Command.Response[0] := 0;
  case Command.Opcode of
    0:
      Selected := False;
    5:
      begin
        Inc(OperatingConditionCalls);
        Command.Response[0] := (LongWord(FunctionCount) shl 28) or VoltageWindow;
        if Command.Argument <> 0 then
          Command.Response[0] := Command.Response[0] or $80000000;
      end;
    8:
      begin
        Command.Error := MmcErrorTimedOut;
        Exit(False);
      end;
    3:
      Command.Response[0] := LongWord(Rca) shl 16;
    7:
      Selected := (Command.Argument shr 16) = Rca;
    52:
      begin
        Write := (Command.Argument and $80000000) <> 0;
        Fn := (Command.Argument shr 28) and 7;
        ReadBack := (Command.Argument and $08000000) <> 0;
        Address := (Command.Argument shr 9) and $1FFFF;
        Value := Byte(Command.Argument);
        if Fn > FunctionCount then
        begin
          Command.Response[0] := $1000 or $200;
          Exit(True);
        end;
        if Write then
        begin
          if Fn = 0 then
          begin
            { IORx follows IOEx at once here. }
            Function0[Address] := Value;
            if Address = $02 then
              Function0[$03] := Value;
          end
          else
            WriteFunction(Fn, Address, Value);
          if LogDirect then
            Log.Add(Format('52 W f%d %.5x=%.2x', [Fn, Address, Value]));
        end
        else if LogDirect then
          Log.Add(Format('52 R f%d %.5x', [Fn, Address]));
        if (not Write) or ReadBack then
        begin
          if Fn = 0 then
            Value := Function0[Address]
          else
            Value := ReadFunction(Fn, Address);
        end;
        Command.Response[0] := $1000 or Value;
      end;
    53:
      begin
        Write := (Command.Argument and $80000000) <> 0;
        Fn := (Command.Argument shr 28) and 7;
        BlockMode := (Command.Argument and $08000000) <> 0;
        Increment := (Command.Argument and $04000000) <> 0;
        Address := (Command.Argument shr 9) and $1FFFF;
        Count := Command.Argument and $1FF;
        if Command.Data = nil then
          Exit(False);
        if BlockMode then
        begin
          if Count <> Command.Data^.BlockCount then
            Exit(False);
          Log.Add(Format('53 %s f%d %.5x %s block %dx%d', [BoolToStr(Write, 'W', 'R'), Fn, Address,
            BoolToStr(Increment, 'inc', 'fix'), Count, Command.Data^.BlockSize]));
          Count := Count * Command.Data^.BlockSize;
        end
        else
        begin
          if Count = 0 then
            Count := 512;
          if (Count <> Command.Data^.BlockSize) or (Command.Data^.BlockCount <> 1) then
            Exit(False);
          Log.Add(Format('53 %s f%d %.5x %s bytes %d', [BoolToStr(Write, 'W', 'R'), Fn, Address,
            BoolToStr(Increment, 'inc', 'fix'), Count]));
        end;
        if not Command.Data^.NoStop then
          Exit(False);
        TransferFunction(Fn, Address, Increment, Write, Command.Data^.Buffer, Count);
        Command.Response[0] := $1000;
      end;
  else
    Command.Error := MmcErrorTimedOut;
    Result := False;
  end;
end;

end.
