{
  A legacy Memory Stick on simulated flash, behind the core's host
  operations: the register file and its window, the commands ms_block
  sends (block read of a page or the extra data, block write, the
  overwrite flag, erase, reset), GET_INT, long data both ways, the host
  reading INT itself in 4-bit mode, injected ECC states, and a power
  cut after a given number of flash operations (nothing happens from
  then until the power is given back).
}

const
  StickBlocks = 1024;
  StickPagesInBlock = 32;
  StickPageBytes = 512;

type
  TStickPage = record
    Data: array[0..StickPageBytes - 1] of Byte;
    Extra: array[0..3] of Byte;
    { Injected: status 1 for a read of this page (0 none). }
    EccStatus: Byte;
  end;

  TStickBlock = array[0..StickPagesInBlock - 1] of TStickPage;

  TStickWriteState = (WriteIdle, WriteWaitingData);

  TSimulatedStick = record
    Flash: array[0..StickBlocks - 1] of TStickBlock;
    Registers: array[0..31] of Byte;
    ReadOffset, ReadLength, WriteOffset, WriteLength: Byte;
    Interrupt: Byte;
    PageBuffer: array[0..StickPageBytes - 1] of Byte;
    WriteState: TStickWriteState;
    WriteBlock: LongInt;
    WritePage: LongInt;
    Powered: Boolean;
    Parallel: Boolean;
    { Flash operations (page programs, flag writes, erases) done, and
      the one after which the power goes (-1 never). }
    FlashOperations: LongInt;
    CutAfter: LongInt;
    Cut: Boolean;
    Requests: LongInt;
    SetCommands: LongInt;
    WindowSets: LongInt;
    GetInterrupts: LongInt;
    Erases: LongInt;
    LastCommand: Byte;
    { A block whose erase fails (-1 none); one whose write fails (-2
      every one). }
    FailErase: LongInt;
    FailWrite: LongInt;
    FailParallel: Boolean;
    { FailWrite fails once only. }
    FailWriteOnce: Boolean;
    { No command ever ends (the INT poll's timeout). }
    Hang: Boolean;
    Reads: LongInt;
  end;

var
  Stick: TSimulatedStick;
  StickHost: TMemstickHost;

procedure EraseStickBlock(Block: LongInt);
var
  Page: LongInt;
begin
  for Page := 0 to StickPagesInBlock - 1 do
  begin
    FillChar(Stick.Flash[Block][Page].Data, StickPageBytes, $FF);
    FillChar(Stick.Flash[Block][Page].Extra, 4, $FF);
    Stick.Flash[Block][Page].EccStatus := 0;
  end;
end;

function FlashOperationAllowed: Boolean;
begin
  if Stick.Cut then
    Exit(False);
  Inc(Stick.FlashOperations);
  if (Stick.CutAfter >= 0) and (Stick.FlashOperations > Stick.CutAfter) then
  begin
    Stick.Cut := True;
    Exit(False);
  end;
  Result := True;
end;

function ParameterBlock: LongInt;
begin
  Result := (LongInt(Stick.Registers[17]) shl 16) or (LongInt(Stick.Registers[18]) shl 8) or Stick.Registers[19];
end;

procedure RunStickCommand(Command: Byte);
var
  Block, Page: LongInt;
  Cp: Byte;
begin
  Stick.LastCommand := Command;
  Inc(Stick.SetCommands);
  Block := ParameterBlock;
  Cp := Stick.Registers[20];
  Page := Stick.Registers[21];
  Stick.Registers[3] := 0;
  Stick.Interrupt := MsInterruptCommandEnd;
  if (Command <> MsCommandReset) and ((Block >= StickBlocks) or (Page >= StickPagesInBlock)) then
  begin
    Stick.Interrupt := MsInterruptCommandEnd or MsInterruptError;
    Exit;
  end;
  case Command of
    MsCommandReset:
      Stick.WriteState := WriteIdle;
    MsCommandBlockRead:
      begin
        Inc(Stick.Reads);
        Move(Stick.Flash[Block][Page].Extra, Stick.Registers[22], 4);
        if Cp <> MsCpExtra then
          Move(Stick.Flash[Block][Page].Data, Stick.PageBuffer, StickPageBytes);
        if Stick.Flash[Block][Page].EccStatus <> 0 then
        begin
          Stick.Registers[3] := Stick.Flash[Block][Page].EccStatus;
          Stick.Interrupt := MsInterruptCommandEnd or MsInterruptError;
        end;
      end;
    MsCommandBlockErase:
      begin
        Inc(Stick.Erases);
        if not FlashOperationAllowed then
          Exit;
        if Block = Stick.FailErase then
          Stick.Interrupt := MsInterruptCommandEnd or MsInterruptError
        else
          EraseStickBlock(Block);
      end;
    MsCommandBlockWrite:
      if Cp = MsCpOverwrite then
      begin
        if not FlashOperationAllowed then
          Exit;
        Stick.Flash[Block][Page].Extra[0] := Stick.Flash[Block][Page].Extra[0] and Stick.Registers[22];
      end
      else
      begin
        Stick.WriteState := WriteWaitingData;
        Stick.WriteBlock := Block;
        Stick.WritePage := 0;
        Stick.Interrupt := MsInterruptBufferRequest;
      end;
  end;
  if Stick.Hang then
    Stick.Interrupt := 0;
  Stick.Registers[1] := Stick.Interrupt;
end;

procedure ProgramStickPage(Data: PByte);
var
  Target: ^TStickPage;
  Index: LongInt;
begin
  if not FlashOperationAllowed then
    Exit;
  if (Stick.WriteBlock = Stick.FailWrite) or (Stick.FailWrite = -2) then
  begin
    if Stick.FailWriteOnce then
      Stick.FailWrite := -1;
    Stick.Interrupt := MsInterruptCommandEnd or MsInterruptError;
    Stick.WriteState := WriteIdle;
    Exit;
  end;
  Target := @Stick.Flash[Stick.WriteBlock][Stick.WritePage];
  { NAND programming only clears bits. }
  for Index := 0 to StickPageBytes - 1 do
    Target^.Data[Index] := Target^.Data[Index] and Data[Index];
  for Index := 0 to 3 do
    Target^.Extra[Index] := Target^.Extra[Index] and Stick.Registers[22 + Index];
  Inc(Stick.WritePage);
  if Stick.WritePage = StickPagesInBlock then
  begin
    Stick.WriteState := WriteIdle;
    Stick.Interrupt := MsInterruptCommandEnd;
  end
  else
    Stick.Interrupt := MsInterruptBufferRequest;
end;

procedure StickRequest(Context: Pointer; var Request: TMemstickRequest);
var
  Index: LongInt;
begin
  Inc(Stick.Requests);
  if not Stick.Powered or Stick.Cut then
  begin
    Request.Error := MemstickErrorNoMedium;
    Exit;
  end;
  case Request.Tpc of
    MsTpcSetReadWriteRegisterAddress:
      begin
        Inc(Stick.WindowSets);
        Stick.ReadOffset := Request.Data[0];
        Stick.ReadLength := Request.Data[1];
        Stick.WriteOffset := Request.Data[2];
        Stick.WriteLength := Request.Data[3];
      end;
    MsTpcReadRegister:
      begin
        if Request.DataLength <> Stick.ReadLength then
          Request.Error := MemstickErrorIo
        else
          for Index := 0 to Request.DataLength - 1 do
            Request.Data[Index] := Stick.Registers[Stick.ReadOffset + Index];
      end;
    MsTpcWriteRegister:
      begin
        if Request.DataLength <> Stick.WriteLength then
          Request.Error := MemstickErrorIo
        else
          for Index := 0 to Request.DataLength - 1 do
            Stick.Registers[Stick.WriteOffset + Index] := Request.Data[Index];
        if (Stick.WriteOffset = MsParameterOffset) and Stick.FailParallel and
           ((Stick.Registers[16] and MsSystemParallel) <> 0) then
          Request.Error := MemstickErrorIo;
      end;
    MsTpcSetCommand:
      RunStickCommand(Request.Data[0]);
    MsTpcGetInterrupt:
      begin
        Inc(Stick.GetInterrupts);
        Request.Data[0] := Stick.Interrupt;
      end;
    MsTpcReadLongData:
      Move(Stick.PageBuffer, Request.Buffer^, Request.Length);
    MsTpcWriteLongData:
      if Stick.WriteState <> WriteWaitingData then
        Request.Error := MemstickErrorIo
      else
        ProgramStickPage(Request.Buffer);
  else
    Request.Error := MemstickErrorIo;
  end;
  if Stick.Cut then
    Request.Error := MemstickErrorNoMedium;
  if Request.NeedCardInterrupt and Stick.Parallel then
    Request.InterruptRegister := Stick.Interrupt;
end;

function StickSetParameter(Context: Pointer; Parameter, Value: Integer): Integer;
begin
  Result := MemstickErrorNone;
  if Parameter = MemstickParameterPower then
  begin
    Stick.Powered := (Value = MemstickPowerOn) and not Stick.Cut;
    Stick.Parallel := False;
    FillChar(Stick.Registers, SizeOf(Stick.Registers), 0);
    Stick.Registers[4] := MemstickTypeLegacy;
    Stick.Registers[6] := MemstickCategoryStorage;
    Stick.Registers[7] := MemstickClassFlash;
    Stick.WriteState := WriteIdle;
    if (Value = MemstickPowerOn) and Stick.Cut then
      Result := MemstickErrorIo;
  end
  else if Parameter = MemstickParameterInterface then
    Stick.Parallel := Value = MemstickParallel4;
end;

procedure PowerStick;
begin
  Stick.Cut := False;
  Stick.CutAfter := -1;
  StickSetParameter(nil, MemstickParameterPower, MemstickPowerOn);
end;

{ A factory-formatted stick: blocks erased, boot blocks at Boot0 and
  Boot1 (-1 none) with the disabled-block table in page 1. }
procedure FormatStick(Boot0, Boot1: LongInt; constref BadBlocks: array of Word);
var
  Block: LongInt;
  Page: PByte;

  procedure WriteBoot(Target: LongInt);
  var
    Index: LongInt;
  begin
    if Target < 0 then
      Exit;
    Page := @Stick.Flash[Target][0].Data[0];
    FillChar(Page^, StickPageBytes, 0);
    Page[0] := 0;
    Page[1] := 1;
    { The disabled-block table: right after the boot page, 2 bytes an
      entry. }
    Page[MsBootSystemEntryOffset + 4] := 0;
    Page[MsBootSystemEntryOffset + 6] := Byte((Length(BadBlocks) * 2) shr 8);
    Page[MsBootSystemEntryOffset + 7] := Byte(Length(BadBlocks) * 2);
    Page[MsBootSystemEntryOffset + 8] := 1;
    Page[MsBootAttributesOffset + 0] := 1;
    Page[MsBootAttributesOffset + 3] := (StickPagesInBlock * StickPageBytes) div 1024;
    Page[MsBootAttributesOffset + 4] := Byte(StickBlocks shr 8);
    Page[MsBootAttributesOffset + 5] := StickBlocks and $FF;
    Page[MsBootAttributesOffset + 6] := Byte(990 shr 8);
    Page[MsBootAttributesOffset + 7] := 990 and $FF;
    Page[MsBootAttributesOffset + 8] := Byte(StickPageBytes shr 8);
    Page[MsBootAttributesOffset + 9] := StickPageBytes and $FF;
    Page[MsBootAttributesOffset + 10] := 16;
    Page[MsBootAttributesOffset + 51] := 1;
    Page := @Stick.Flash[Target][1].Data[0];
    FillChar(Page^, StickPageBytes, $FF);
    for Index := 0 to High(BadBlocks) do
    begin
      Page[Index * 2] := Byte(BadBlocks[Index] shr 8);
      Page[Index * 2 + 1] := Byte(BadBlocks[Index]);
    end;
    for Index := 0 to StickPagesInBlock - 1 do
      Stick.Flash[Target][Index].Extra[1] := $FF and not MsManagementSystem;
  end;

begin
  for Block := 0 to StickBlocks - 1 do
    EraseStickBlock(Block);
  WriteBoot(Boot0);
  WriteBoot(Boot1);
  Stick.FailErase := -1;
  Stick.FailWrite := -1;
  Stick.FailParallel := False;
  Stick.FailWriteOnce := False;
  Stick.Hang := False;
  PowerStick;
end;

{ A block written outside the driver: every page Fill, the extra data
  Overwrite, Management and Lba. }
procedure PlaceBlock(Block: LongInt; Lba: Word; Fill, Overwrite, Management: Byte);
var
  Page: LongInt;
begin
  for Page := 0 to StickPagesInBlock - 1 do
  begin
    FillChar(Stick.Flash[Block][Page].Data, StickPageBytes, Fill);
    Stick.Flash[Block][Page].Extra[0] := Overwrite;
    Stick.Flash[Block][Page].Extra[1] := Management;
    Stick.Flash[Block][Page].Extra[2] := Byte(Lba shr 8);
    Stick.Flash[Block][Page].Extra[3] := Byte(Lba);
  end;
end;

procedure InitializeStickHost(Parallel4: Boolean);
begin
  FillChar(StickHost, SizeOf(StickHost), 0);
  StickHost.Operations.Request := @StickRequest;
  StickHost.Operations.SetParameter := @StickSetParameter;
  StickHost.Capabilities := MemstickCapAutoGetInterrupt;
  if Parallel4 then
    StickHost.Capabilities := StickHost.Capabilities or MemstickCapParallel4;
end;
