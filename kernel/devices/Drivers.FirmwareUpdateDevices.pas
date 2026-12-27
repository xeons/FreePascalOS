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
  The devices a firmware updater uses (Linux 7.3.7's
  drivers/firmware/efi/capsule-loader.c and esrt.c's sysfs files):

  - /dev/efi_capsule_loader (root's, rw-------): a capsule written to
    it, in one write or many, goes to the firmware. The first 28 bytes
    are its EFI_CAPSULE_HEADER: once they are there, the image size it
    gives is the capsule's, which the firmware is asked about
    (QueryCapsuleCapabilities: "capsule not supported" if it refuses);
    the bytes are kept in pages of their own, and when the last byte
    of the image has come the capsule is mapped whole and handed to the
    firmware (Firmware.Capsules), its pages the firmware's from then on.
    More bytes than the header said ("capsule upload size exceeded
    header defined size") or a failed update end the open's capsule: its
    pages are freed and further writes fail (EIO). Closing before the
    end frees them ("capsule upload not complete"). Only where the
    runtime services are there.
  - /dev/esrt (root's, r--------): the ESRT as text, a line for each of
    the files Linux has under /sys/firmware/efi/esrt, its path the key
    ("fw_resource_count=2", "entries/entry0/fw_class=<guid>"), in
    Linux's formats (capsule_flags in hexadecimal with 0x, the others
    decimal, the class GUID in its usual lower case text). Only with an
    ESRT.

  Linux's Quark X1000 quirk (the CSH header before the capsule) is not
  here: no such machine runs this.
}
unit Drivers.FirmwareUpdateDevices;

{$mode objfpc}
{$pointermath on}

interface

{ After the runtime services and the ESRT were read. }
procedure InitializeFirmwareUpdateDevices;

implementation

uses
  Abi.SystemCalls,
  Boot.FirmwareResources,
  Runtime.Memory,
  Runtime.Text,
  Memory.Layout,
  Memory.PhysicalPages,
  Memory.PageMapping,
  Memory.KernelHeap,
  Io.Manager,
  Firmware.UefiRuntime,
  Firmware.Capsules,
  Firmware.SystemResources,
  Debug.Output;

const
  PageBytes = 4096;
  OwnerReadWrite = $180; { rw------- }
  OwnerRead = $100; { r-------- }
  NoFurtherWrite = -1;
  EsrtTextCapacity = 256 + EsrtMaximumEntries * 512;

type
  { struct capsule_info. }
  TCapsuleInfo = record
    Header: TCapsuleHeader;
    ResetType: LongInt;
    Index: Int64;
    Count: QWord;
    TotalSize: QWord;
    PageBytesRemain: QWord;
    { Each page's physical address. }
    Pages: PQWord;
  end;
  PCapsuleInfo = ^TCapsuleInfo;

  TEsrtText = record
    Text: PChar;
    Length: QWord;
    Position: QWord;
  end;
  PEsrtText = ^TEsrtText;

procedure Report(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('efi');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ --- The capsule loader ------------------------------------------------------- }

{ efi_free_all_buff_pages. }
procedure FreeAllPages(Info: PCapsuleInfo);
begin
  while Info^.Index > 0 do
  begin
    Dec(Info^.Index);
    FreePhysicalPage(Info^.Pages[Info^.Index]);
  end;
  Info^.Index := NoFurtherWrite;
end;

{ __efi_capsule_setup_info. }
function SetUpInfoFor(Info: PCapsuleInfo): LongInt;
var
  PagesNeeded: QWord;
  Pages: PQWord;
begin
  PagesNeeded := (Info^.TotalSize + PageBytes - 1) div PageBytes;
  if PagesNeeded = 0 then
  begin
    Report('invalid capsule size');
    Exit(ErrorInvalidArgument);
  end;
  Result := CapsuleSupported(Info^.Header.Guid, Info^.Header.Flags, Info^.Header.ImageSize, Info^.ResetType);
  if Result <> ErrorNone then
  begin
    Report('capsule not supported');
    Exit;
  end;
  { krealloc with __GFP_ZERO: the pages so far kept. }
  Pages := AllocateZeroedKernelMemory(PagesNeeded * SizeOf(QWord));
  if Pages = nil then
    Exit(ErrorOutOfMemory);
  if Info^.Index > 0 then
    CopyMemory(Pages, Info^.Pages, QWord(Info^.Index) * SizeOf(QWord));
  FreeKernelMemory(Info^.Pages);
  Info^.Pages := Pages;
  Result := ErrorNone;
end;

{ efi_capsule_setup_info (x86's, without the Quark quirk): the header
  once HeaderBytes of the first page are there. }
function SetUpInfo(Info: PCapsuleInfo; FirstPage: PByte; HeaderBytes: QWord): LongInt;
begin
  if HeaderBytes < SizeOf(TCapsuleHeader) then
    Exit(ErrorNone);
  Info^.TotalSize := 0;
  CopyMemory(@Info^.Header, FirstPage, SizeOf(TCapsuleHeader));
  Info^.TotalSize := Info^.TotalSize + Info^.Header.ImageSize;
  Result := SetUpInfoFor(Info);
end;

{ efi_capsule_submit_update. }
function SubmitUpdate(Info: PCapsuleInfo): LongInt;
var
  Capsule: PCapsuleHeader;
begin
  Capsule := PCapsuleHeader(MapPhysicalPageList(Info^.Pages, QWord(Info^.Index)));
  if Capsule = nil then
    Exit(ErrorOutOfMemory);
  Result := UpdateCapsule(Capsule, Info^.Pages);
  UnmapPhysicalPageList(Capsule, QWord(Info^.Index));
  if Result <> ErrorNone then
  begin
    Report('capsule update failed');
    Exit;
  end;
  Info^.Index := NoFurtherWrite;
  if (Info^.Header.Flags and CapsulePersistAcrossReset) <> 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('efi');
    DebugWrite('Successfully uploaded capsule file with reboot type ''');
    if Info^.ResetType = 0 then
      DebugWrite('RESET_COLD')
    else if Info^.ResetType = 1 then
      DebugWrite('RESET_WARM')
    else
      DebugWrite('RESET_SHUTDOWN');
    DebugWriteLine('''');
    DebugEndMessage;
  end
  else
    Report('Successfully processed capsule file');
end;

{ efi_capsule_write for one piece, within a page: its bytes taken, or an
  error (negative). }
function WritePiece(Info: PCapsuleInfo; Data: PByte; Bytes: QWord): Int64;
var
  Page: QWord;
  Target: PByte;
  Written: QWord;
  Status: LongInt;
begin
  if Bytes = 0 then
    Exit(0);
  if Info^.Index < 0 then
    Exit(-ErrorIo);
  if Info^.PageBytesRemain = 0 then
  begin
    Page := AllocatePhysicalPage(PageUsageGeneral);
    if Page = 0 then
    begin
      FreeAllPages(Info);
      Exit(-ErrorOutOfMemory);
    end;
    Info^.Pages[Info^.Index] := Page;
    Info^.PageBytesRemain := PageBytes;
    Inc(Info^.Index);
  end
  else
    Page := Info^.Pages[Info^.Index - 1];
  Target := PByte(PhysicalToVirtual(Page)) + (PageBytes - Info^.PageBytesRemain);
  Written := Bytes;
  if Written > Info^.PageBytesRemain then
    Written := Info^.PageBytesRemain;
  CopyMemory(Target, Data, Written);
  Info^.PageBytesRemain := Info^.PageBytesRemain - Written;
  if Info^.Header.HeaderSize = 0 then
  begin
    Status := SetUpInfo(Info, Target - Info^.Count, Info^.Count + Written);
    if Status <> ErrorNone then
    begin
      FreeAllPages(Info);
      Exit(-Status);
    end;
  end;
  Info^.Count := Info^.Count + Written;
  if (Info^.Header.HeaderSize > 0) and (Info^.Count >= Info^.TotalSize) then
  begin
    if Info^.Count > Info^.TotalSize then
    begin
      Report('capsule upload size exceeded header defined size');
      FreeAllPages(Info);
      Exit(-ErrorInvalidArgument);
    end;
    Status := SubmitUpdate(Info);
    if Status <> ErrorNone then
    begin
      FreeAllPages(Info);
      Exit(-Status);
    end;
  end;
  Result := Written;
end;

function OpenCapsuleLoader(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Info: PCapsuleInfo;
begin
  Info := AllocateZeroedKernelMemory(SizeOf(TCapsuleInfo));
  if Info = nil then
    Exit(ErrorOutOfMemory);
  Info^.Pages := AllocateZeroedKernelMemory(SizeOf(QWord));
  if Info^.Pages = nil then
  begin
    FreeKernelMemory(Info);
    Exit(ErrorOutOfMemory);
  end;
  Request.OpenFile^.Context := Info;
  Result := ErrorNone;
end;

{ Linux takes one page's worth a write and the caller writes the rest;
  here the pieces are taken in turn until the buffer is used up, the
  capsule went to the firmware (the rest is the next write's, which
  fails), or a piece failed (its error, the bytes before it lost with
  the capsule, as Linux's next write would fail). }
function WriteCapsuleLoader(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Info: PCapsuleInfo;
  Taken: QWord;
  Piece: Int64;
begin
  Info := PCapsuleInfo(Request.OpenFile^.Context);
  Request.Information := 0;
  Taken := 0;
  while Taken < Request.Length do
  begin
    if (Taken > 0) and (Info^.Index < 0) then
      Break;
    Piece := WritePiece(Info, PByte(Request.Buffer) + Taken, Request.Length - Taken);
    if Piece < 0 then
      Exit(LongInt(-Piece));
    Taken := Taken + QWord(Piece);
  end;
  Request.Information := Int64(Taken);
  Result := ErrorNone;
end;

{ efi_capsule_release. }
function CloseCapsuleLoader(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Info: PCapsuleInfo;
begin
  Info := PCapsuleInfo(Request.OpenFile^.Context);
  if Info <> nil then
  begin
    if (Info^.Index > 0) and ((Info^.Header.HeaderSize = 0) or (Info^.Count < Info^.TotalSize)) then
    begin
      Report('capsule upload not complete');
      FreeAllPages(Info);
    end;
    FreeKernelMemory(Info^.Pages);
    FreeKernelMemory(Info);
    Request.OpenFile^.Context := nil;
  end;
  Result := ErrorNone;
end;

{ --- /dev/esrt ---------------------------------------------------------------- }

procedure Append(var Text: TEsrtText; Part: PChar);
var
  Bytes: PtrUInt;
begin
  Bytes := TextLength(Part);
  if Text.Length + Bytes >= EsrtTextCapacity then
    Exit;
  CopyMemory(Text.Text + Text.Length, Part, Bytes);
  Text.Length := Text.Length + Bytes;
  Text.Text[Text.Length] := #0;
end;

procedure AppendDecimal(var Text: TEsrtText; Value: QWord);
var
  Number: TNumberText;
begin
  Append(Text, FormatDecimal(Value, Number));
end;

procedure AppendLowerHex(var Text: TEsrtText; Value: QWord; Digits: LongWord);
const
  HexDigits: PChar = '0123456789abcdef';
var
  Buffer: array[0..16] of Char;
  Index: LongWord;
begin
  if Digits > 16 then
    Digits := 16;
  Index := Digits;
  Buffer[Index] := #0;
  while Index > 0 do
  begin
    Dec(Index);
    Buffer[Index] := HexDigits[Value and 15];
    Value := Value shr 4;
  end;
  Append(Text, @Buffer[0]);
end;

{ %x's digits: no leading zeros. }
function HexDigitsOf(Value: QWord): LongWord;
begin
  Result := 1;
  while (Value shr 4) <> 0 do
  begin
    Value := Value shr 4;
    Inc(Result);
  end;
end;

{ %pUl: the first three fields little-endian. }
procedure AppendGuid(var Text: TEsrtText; const Guid: TEsrtGuid);
var
  Index: Integer;
begin
  AppendLowerHex(Text, PLongWord(@Guid[0])^, 8);
  Append(Text, '-');
  AppendLowerHex(Text, PWord(@Guid[4])^, 4);
  Append(Text, '-');
  AppendLowerHex(Text, PWord(@Guid[6])^, 4);
  Append(Text, '-');
  AppendLowerHex(Text, Guid[8], 2);
  AppendLowerHex(Text, Guid[9], 2);
  Append(Text, '-');
  for Index := 10 to 15 do
    AppendLowerHex(Text, Guid[Index], 2);
end;

procedure AppendEntryField(var Text: TEsrtText; Entry: LongWord; Name: PChar);
begin
  Append(Text, 'entries/entry');
  AppendDecimal(Text, Entry);
  Append(Text, '/');
  Append(Text, Name);
  Append(Text, '=');
end;

procedure AppendEntryNumber(var Text: TEsrtText; Entry: LongWord; Name: PChar; Value: LongWord);
begin
  AppendEntryField(Text, Entry, Name);
  AppendDecimal(Text, Value);
  Append(Text, #10);
end;

procedure BuildEsrtText(var Text: TEsrtText);
var
  Table: PEsrtHeader;
  Entry: PEsrtEntry;
  Index: LongWord;
begin
  Table := SystemResourceTable;
  Append(Text, 'fw_resource_count=');
  AppendDecimal(Text, Table^.ResourceCount);
  Append(Text, #10'fw_resource_count_max=');
  AppendDecimal(Text, Table^.ResourceCountMaximum);
  Append(Text, #10'fw_resource_version=');
  AppendDecimal(Text, Table^.ResourceVersion);
  Append(Text, #10);
  Index := 0;
  Entry := SystemResourceEntry(0);
  while Entry <> nil do
  begin
    AppendEntryField(Text, Index, 'fw_class');
    AppendGuid(Text, Entry^.FirmwareClass);
    Append(Text, #10);
    AppendEntryNumber(Text, Index, 'fw_type', Entry^.FirmwareType);
    AppendEntryNumber(Text, Index, 'fw_version', Entry^.FirmwareVersion);
    AppendEntryNumber(Text, Index, 'lowest_supported_fw_version', Entry^.LowestSupportedVersion);
    AppendEntryField(Text, Index, 'capsule_flags');
    Append(Text, '0x');
    AppendLowerHex(Text, Entry^.CapsuleFlags, HexDigitsOf(Entry^.CapsuleFlags));
    Append(Text, #10);
    AppendEntryNumber(Text, Index, 'last_attempt_version', Entry^.LastAttemptVersion);
    AppendEntryNumber(Text, Index, 'last_attempt_status', Entry^.LastAttemptStatus);
    Inc(Index);
    Entry := SystemResourceEntry(Index);
  end;
end;

function OpenEsrt(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Text: PEsrtText;
begin
  Text := AllocateZeroedKernelMemory(SizeOf(TEsrtText));
  if Text = nil then
    Exit(ErrorOutOfMemory);
  Text^.Text := AllocateZeroedKernelMemory(EsrtTextCapacity);
  if Text^.Text = nil then
  begin
    FreeKernelMemory(Text);
    Exit(ErrorOutOfMemory);
  end;
  BuildEsrtText(Text^);
  Request.OpenFile^.Context := Text;
  Result := ErrorNone;
end;

function ReadEsrt(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Text: PEsrtText;
  Bytes: QWord;
begin
  Text := PEsrtText(Request.OpenFile^.Context);
  Bytes := Text^.Length - Text^.Position;
  if Bytes > Request.Length then
    Bytes := Request.Length;
  CopyMemory(Request.Buffer, Text^.Text + Text^.Position, Bytes);
  Text^.Position := Text^.Position + Bytes;
  Request.Information := Int64(Bytes);
  Result := ErrorNone;
end;

function CloseEsrt(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Text: PEsrtText;
begin
  Text := PEsrtText(Request.OpenFile^.Context);
  if Text <> nil then
  begin
    FreeKernelMemory(Text^.Text);
    FreeKernelMemory(Text);
    Request.OpenFile^.Context := nil;
  end;
  Result := ErrorNone;
end;

procedure InitializeFirmwareUpdateDevices;
var
  Dispatch: TDispatchTable;
  Driver: PDriverObject;
begin
  if UefiRuntimeIsAvailable then
  begin
    FillMemory(@Dispatch, SizeOf(Dispatch), 0);
    Dispatch[IoFunctionOpen] := @OpenCapsuleLoader;
    Dispatch[IoFunctionClose] := @CloseCapsuleLoader;
    Dispatch[IoFunctionWrite] := @WriteCapsuleLoader;
    Driver := CreateDriver('efi_capsule_loader', Dispatch);
    if (Driver = nil) or
      (CreateDevice(Driver, 'efi_capsule_loader', DeviceKindCharacter, OwnerReadWrite, 0) = nil) then
      Report('Unable to register capsule loader device');
  end;
  if SystemResourceTable <> nil then
  begin
    FillMemory(@Dispatch, SizeOf(Dispatch), 0);
    Dispatch[IoFunctionOpen] := @OpenEsrt;
    Dispatch[IoFunctionClose] := @CloseEsrt;
    Dispatch[IoFunctionRead] := @ReadEsrt;
    Driver := CreateDriver('esrt', Dispatch);
    if (Driver = nil) or (CreateDevice(Driver, 'esrt', DeviceKindCharacter, OwnerRead, 0) = nil) then
      Report('could not create /dev/esrt');
  end;
end;

end.
