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
  Running commands on an SD host controller slot, with or without data
  (split from Drivers.Sdhci.Host; the header there says how): the lines
  free, the status dropped, the argument, transfer mode and command
  written, the wait for completion, the recovery after an error, and
  data by ADMA2 through the bounce buffer or by the processor.
}
unit Drivers.Sdhci.Commands;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Sdhci.Host;

{ Runs a command without data. ResponseKind is CommandResponse* with
  CommandCrcCheck / CommandIndexCheck as the response type needs. The
  response is in Host^.Response. }
function RunCommand(Host: PSdhciHost; Index: Byte; Argument: LongWord; ResponseKind: Word): Boolean;
{ Runs a command that moves BlockCount blocks of BlockSize bytes between
  the card and Buffer (at most SdhciBounceBytes); multiple blocks end
  with an automatic CMD12. }
function RunDataCommand(Host: PSdhciHost; Index: Byte; Argument: LongWord; IsRead: Boolean;
  BlockCount, BlockSize: LongWord; Buffer: PByte; AutoStop: Boolean = True): Boolean;

{ Sends a command with TransferMode set (block size and count already
  written) and waits for its "command complete". }
function SdhciIssueCommand(Host: PSdhciHost; Index: Byte; Argument: LongWord; ResponseKind: Word;
  TransferMode: Word; UsesData: Boolean): Boolean;
function SdhciWaitForLinesFree(Host: PSdhciHost; Lines: LongWord): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Drivers.Sdhci.Registers,
  Drivers.Mmc.Commands,
  Io.Dma;

const
  CommandTimeoutMilliseconds = 1000;
  DataTimeoutMilliseconds = 5000;

{ --- Commands ------------------------------------------------------------------ }

function WaitForLinesFree(Host: PSdhciHost; Lines: LongWord): Boolean;
var
  Deadline: QWord;
begin
  Deadline := ClockTickCount + MillisecondsToTicks(CommandTimeoutMilliseconds) + 1;
  while (SdhciRead32(Host, SdhciPresentState) and Lines) <> 0 do
  begin
    if ClockTickCount > Deadline then
      Exit(False);
    CpuRelax;
  end;
  Result := True;
end;

procedure ReadResponse(Host: PSdhciHost);
var
  Index: Integer;
begin
  for Index := 0 to 3 do
    Host^.Response[Index] := SdhciRead32(Host, SdhciResponse + LongWord(Index) * 4);
end;

{ After a failed command: the lines it used are reset. }
procedure RecoverFromError(Host: PSdhciHost; Status: LongWord; UsedData: Boolean);
begin
  Host^.LastError := Status;
  if Status = 0 then
    Host^.LastError := ErrorCommandTimeout or ErrorDataTimeout;
  SdhciResetLines(Host, ResetCommandLine);
  if UsedData or ((Status and ErrorsOfData) <> 0) then
    SdhciResetLines(Host, ResetDataLine);
  SdhciClearStatus(Host);
end;

{ Sends the command (the argument, then transfer mode and command in
  one write) and waits for it to complete. }
function IssueCommand(Host: PSdhciHost; Index: Byte; Argument: LongWord; ResponseKind: Word;
  TransferMode: Word; UsesData: Boolean): Boolean;
var
  Lines: LongWord;
  Command: LongWord;
  Status: LongWord;
begin
  Result := False;
  Lines := PresentCommandInhibit;
  if UsesData or ((ResponseKind and 3) = CommandResponse48Busy) then
    Lines := Lines or PresentDataInhibit;
  if not WaitForLinesFree(Host, Lines) then
  begin
    RecoverFromError(Host, 0, UsesData);
    Exit;
  end;
  SdhciClearStatus(Host);
  Command := (LongWord(Index) shl CommandIndexShift) or ResponseKind;
  if UsesData then
    Command := Command or CommandDataPresent;
  SdhciWrite32(Host, SdhciArgument, Argument);
  SdhciWrite32(Host, SdhciTransferMode, TransferMode or (Command shl 16));
  Status := SdhciWaitForStatus(Host, InterruptCommandComplete, CommandTimeoutMilliseconds);
  if (Status and InterruptCommandComplete) = 0 then
  begin
    RecoverFromError(Host, Status, UsesData);
    Exit;
  end;
  ReadResponse(Host);
  Result := True;
end;

function RunCommand(Host: PSdhciHost; Index: Byte; Argument: LongWord; ResponseKind: Word): Boolean;
var
  Status: LongWord;
begin
  Result := IssueCommand(Host, Index, Argument, ResponseKind, 0, False);
  if not Result or ((ResponseKind and 3) <> CommandResponse48Busy) then
    Exit;
  { The busy signal ends with "transfer complete". }
  Status := SdhciWaitForStatus(Host, InterruptTransferComplete, DataTimeoutMilliseconds);
  Result := (Status and InterruptTransferComplete) <> 0;
  if not Result then
    RecoverFromError(Host, Status, True);
end;

{ ADMA2 descriptors for ByteCount bytes of the bounce buffer. }
procedure BuildAdmaTable(Host: PSdhciHost; ByteCount: LongWord);
var
  Descriptors: PLongWord;
  Offset: LongWord;
  Piece: LongWord;
  Attributes: LongWord;
  Index: LongWord;
begin
  Descriptors := PLongWord(Host^.AdmaTable.Address);
  Offset := 0;
  Index := 0;
  while Offset < ByteCount do
  begin
    Piece := ByteCount - Offset;
    if Piece > AdmaPieceBytes then
      Piece := AdmaPieceBytes;
    Attributes := AdmaValid or AdmaTransfer;
    if Offset + Piece >= ByteCount then
      Attributes := Attributes or AdmaEnd;
    Descriptors[Index * 2] := Attributes or (Piece shl 16);
    Descriptors[Index * 2 + 1] := LongWord(Host^.Bounce.DeviceAddress + Offset);
    Offset := Offset + Piece;
    Inc(Index);
  end;
  FullMemoryBarrier;
end;

{ Moves the data of the command just issued through the buffer data
  port, a block at a time. }
function TransferByProcessor(Host: PSdhciHost; IsRead: Boolean; BlockCount, BlockSize: LongWord;
  Buffer: PByte): Boolean;
var
  Block: LongWord;
  Word32: LongWord;
  Status: LongWord;
  ReadyBit: LongWord;
  Words: PLongWord;
  Tail: PByte;
  TailBytes: LongWord;
  TailIndex: LongWord;
  Scratch: LongWord;
begin
  Result := False;
  if IsRead then
    ReadyBit := InterruptBufferReadReady
  else
    ReadyBit := InterruptBufferWriteReady;
  for Block := 1 to BlockCount do
  begin
    Status := SdhciWaitForStatus(Host, ReadyBit, DataTimeoutMilliseconds);
    if (Status and ReadyBit) = 0 then
    begin
      Host^.LastError := Status;
      Exit;
    end;
    Words := PLongWord(Buffer + (Block - 1) * BlockSize);
    for Word32 := 1 to BlockSize div 4 do
      if IsRead then
        Words[Word32 - 1] := SdhciRead32(Host, SdhciBufferData)
      else
        SdhciWrite32(Host, SdhciBufferData, Words[Word32 - 1]);
    { A byte-mode block (SDIO's CMD53) that is not whole words: the last
      word's low bytes (sdhci_read_block_pio's scratch). }
    TailBytes := BlockSize and 3;
    if TailBytes <> 0 then
    begin
      Tail := Buffer + (Block - 1) * BlockSize + (BlockSize and not LongWord(3));
      if IsRead then
      begin
        Scratch := SdhciRead32(Host, SdhciBufferData);
        for TailIndex := 0 to TailBytes - 1 do { unsigned-loop: TailBytes is 1 to 3 here }
          Tail[TailIndex] := Byte(Scratch shr (TailIndex * 8));
      end
      else
      begin
        Scratch := 0;
        for TailIndex := 0 to TailBytes - 1 do { unsigned-loop: TailBytes is 1 to 3 here }
          Scratch := Scratch or (LongWord(Tail[TailIndex]) shl (TailIndex * 8));
        SdhciWrite32(Host, SdhciBufferData, Scratch);
      end;
    end;
  end;
  Result := True;
end;

function RunDataCommand(Host: PSdhciHost; Index: Byte; Argument: LongWord; IsRead: Boolean;
  BlockCount, BlockSize: LongWord; Buffer: PByte; AutoStop: Boolean): Boolean;
var
  ByteCount: LongWord;
  TransferMode: Word;
  Status: LongWord;
  Control: Byte;
begin
  Result := False;
  ByteCount := BlockCount * BlockSize;
  if (BlockCount = 0) or (ByteCount > SdhciBounceBytes) or (BlockCount > $FFFF) then
    Exit;
  TransferMode := TransferBlockCountEnable;
  if IsRead then
    TransferMode := TransferMode or TransferRead;
  { Several blocks: CMD12 after them (mrq->stop), not after SDIO's CMD53. }
  if BlockCount > 1 then
  begin
    TransferMode := TransferMode or TransferMultipleBlocks;
    if AutoStop then
      TransferMode := TransferMode or TransferAutoCommand12;
  end;

  Control := SdhciRead8(Host, SdhciHostControl1) and not HostControlDmaMask;
  if Host^.UsesAdma then
  begin
    if IsRead then
      PrepareDmaFromDevice(Host^.Dma, Host^.Bounce.Address, ByteCount)
    else
    begin
      CopyMemory(Host^.Bounce.Address, Buffer, ByteCount);
      PrepareDmaToDevice(Host^.Dma, Host^.Bounce.Address, ByteCount);
    end;
    BuildAdmaTable(Host, ByteCount);
    SdhciWrite32(Host, SdhciAdmaAddress, LongWord(Host^.AdmaTable.DeviceAddress));
    SdhciWrite32(Host, SdhciAdmaAddressHigh, LongWord(Host^.AdmaTable.DeviceAddress shr 32));
    Control := Control or HostControlAdma32;
    TransferMode := TransferMode or TransferDmaEnable;
  end;
  SdhciWrite8(Host, SdhciHostControl1, Control);
  SdhciWrite32(Host, SdhciBlockSize, (BlockSize and $FFF) or BlockSizeBoundary512K or (BlockCount shl 16));

  if not IssueCommand(Host, Index, Argument, CommandResponse48 or CommandCrcCheck or CommandIndexCheck,
    TransferMode, True) then
    Exit;
  if not Host^.UsesAdma and not TransferByProcessor(Host, IsRead, BlockCount, BlockSize, Buffer) then
  begin
    RecoverFromError(Host, Host^.LastError, True);
    if (BlockCount > 1) and AutoStop then
      RunCommand(Host, MmcStopTransmission, 0, CommandResponse48Busy or CommandTypeAbort);
    Exit;
  end;
  Status := SdhciWaitForStatus(Host, InterruptTransferComplete, DataTimeoutMilliseconds);
  if ((Status and InterruptTransferComplete) = 0) or ((Status and ErrorsAll) <> 0) then
  begin
    RecoverFromError(Host, Status, True);
    if (BlockCount > 1) and AutoStop then
      RunCommand(Host, MmcStopTransmission, 0, CommandResponse48Busy or CommandTypeAbort);
    Exit;
  end;
  if Host^.UsesAdma and IsRead then
  begin
    FinishDmaFromDevice(Host^.Dma, Host^.Bounce.Address, ByteCount);
    CopyMemory(Buffer, Host^.Bounce.Address, ByteCount);
  end;
  Result := True;
end;

function SdhciIssueCommand(Host: PSdhciHost; Index: Byte; Argument: LongWord; ResponseKind: Word;
  TransferMode: Word; UsesData: Boolean): Boolean;
begin
  Result := IssueCommand(Host, Index, Argument, ResponseKind, TransferMode, UsesData);
end;

function SdhciWaitForLinesFree(Host: PSdhciHost; Lines: LongWord): Boolean;
begin
  Result := WaitForLinesFree(Host, Lines);
end;

end.
