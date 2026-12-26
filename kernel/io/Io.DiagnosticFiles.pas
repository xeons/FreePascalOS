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
  A driver's diagnostic views, what Linux puts in a debugfs directory
  (pmc_core/ltr_show, amd_pmf/current_power_limits): one character
  device /dev/NAME for root, whose read gives every view the driver
  has, each under a line "==> VIEW <==" (as head(1) prints files), in
  the reference's own format; a write of "VIEW TEXT" hands TEXT to that
  view's write routine (echo "ltr_ignore 3" > /dev/pmc_core, where
  Linux has echo 3 > pmc_core/ltr_ignore). The text is made when the
  file is opened (up to 64 KiB) and read from there, so one read of
  the file sees one moment.

  The driver's routines run at passive level in the reader's thread,
  one at a time per file (its mutex). RemoveDiagnosticFile takes the
  file out of /dev and waits for a routine under way; after it returns
  none of the driver's routines is called again (an open file reads
  what it already has, a write fails).
}
unit Io.DiagnosticFiles;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.ViewText;

const
  DiagnosticViewLimit = 32;
  DiagnosticTextBytes = 64 * 1024;

type
  { Writes view Index into View. }
  TDiagnosticRender = procedure(Context: Pointer; Index: LongInt; var View: TViewText);
  { The view's write: Count (taken) or a negative error. }
  TDiagnosticWrite = function(Context: Pointer; Index: LongInt; Text: PChar; Count: LongWord): LongInt;

  TDiagnosticViews = record
    Count: LongInt;
    Names: array[0..DiagnosticViewLimit - 1] of PChar;
    { The views a read shows (a write-only one, Linux's ltr_restore, is
      left out) and those taking writes. }
    Readable: array[0..DiagnosticViewLimit - 1] of Boolean;
    Writable: array[0..DiagnosticViewLimit - 1] of Boolean;
    Render: TDiagnosticRender;
    Write: TDiagnosticWrite;
    Context: Pointer;
  end;

  PDiagnosticFile = Pointer;

procedure StartDiagnosticViews(out Views: TDiagnosticViews; Render: TDiagnosticRender;
  Write: TDiagnosticWrite; Context: Pointer);
procedure AddDiagnosticView(var Views: TDiagnosticViews; Name: PChar; Readable, Writable: Boolean);
{ /dev/Name with Views (copied); nil if it could not be made. Passive
  level. }
function CreateDiagnosticFile(Name: PChar; constref Views: TDiagnosticViews): PDiagnosticFile;
procedure RemoveDiagnosticFile(var DiagnosticFile: PDiagnosticFile);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Kernel.Mutex,
  Memory.KernelHeap,
  Io.Manager,
  Debug.Output;

const
  MaximumFiles = 16;
  RootReadWrite = $180;
  WriteLimit = 256;

type
  PFileRecord = ^TFileRecord;
  TFileRecord = record
    Used: Boolean;
    Name: array[0..31] of Char;
    Device: PDeviceObject;
    Lock: TMutex;
    Views: TDiagnosticViews;
    Live: Boolean;
  end;

  POpenText = ^TOpenText;
  TOpenText = record
    Length: PtrUInt;
    Position: PtrUInt;
    Text: array[0..DiagnosticTextBytes - 1] of Char;
  end;

var
  Files: array[0..MaximumFiles - 1] of TFileRecord;
  FilesLock: TMutex;
  FilesReady: Boolean = False;
  Driver: PDriverObject = nil;

procedure StartDiagnosticViews(out Views: TDiagnosticViews; Render: TDiagnosticRender;
  Write: TDiagnosticWrite; Context: Pointer);
begin
  FillMemory(@Views, SizeOf(Views), 0);
  Views.Render := Render;
  Views.Write := Write;
  Views.Context := Context;
end;

procedure AddDiagnosticView(var Views: TDiagnosticViews; Name: PChar; Readable, Writable: Boolean);
begin
  if Views.Count >= DiagnosticViewLimit then
    Exit;
  Views.Names[Views.Count] := Name;
  Views.Readable[Views.Count] := Readable;
  Views.Writable[Views.Count] := Writable;
  Inc(Views.Count);
end;

function RecordOf(Device: PDeviceObject): PFileRecord;
begin
  Result := PFileRecord(Device^.Extension);
end;

function OpenDiagnostic(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Record_: PFileRecord;
  Open: POpenText;
  View: TViewText;
  Index: LongInt;
  First: Boolean;
begin
  Record_ := RecordOf(Device);
  Open := POpenText(AllocateZeroedKernelMemory(SizeOf(TOpenText)));
  if Open = nil then
    Exit(ErrorOutOfMemory);
  StartViewText(View, @Open^.Text[0], SizeOf(Open^.Text));
  AcquireMutex(Record_^.Lock);
  if Record_^.Live then
  begin
    First := True;
    for Index := 0 to Record_^.Views.Count - 1 do
    begin
      if not Record_^.Views.Readable[Index] then
        Continue;
      if not First then
        AddViewCharacter(View, #10);
      First := False;
      AddViewText(View, '==> ');
      AddViewText(View, Record_^.Views.Names[Index]);
      AddViewText(View, ' <=='#10);
      Record_^.Views.Render(Record_^.Views.Context, Index, View);
      { A view whose last line has no newline (Linux's etr3). }
      if (View.Length > 0) and (View.Buffer[View.Length - 1] <> #10) then
        AddViewCharacter(View, #10);
    end;
  end;
  ReleaseMutex(Record_^.Lock);
  Open^.Length := View.Length;
  Request.OpenFile^.Context := Open;
  Result := ErrorNone;
end;

function CloseDiagnostic(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  FreeKernelMemory(Request.OpenFile^.Context);
  Request.OpenFile^.Context := nil;
  Result := ErrorNone;
end;

function ReadDiagnostic(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Open: POpenText;
  Count: PtrUInt;
begin
  Open := POpenText(Request.OpenFile^.Context);
  Count := 0;
  if (Open <> nil) and (Open^.Position < Open^.Length) then
  begin
    Count := Open^.Length - Open^.Position;
    if Count > Request.Length then
      Count := Request.Length;
    CopyMemory(Request.Buffer, @Open^.Text[Open^.Position], Count);
    Inc(Open^.Position, Count);
  end;
  Request.Information := Count;
  Result := ErrorNone;
end;

{ "VIEW TEXT": the view by name, then its text. }
function WriteDiagnostic(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Record_: PFileRecord;
  Text: array[0..WriteLimit] of Char;
  Count: PtrUInt;
  Split: PtrUInt;
  Index: LongInt;
  Found: LongInt;
  Answer: LongInt;
begin
  Record_ := RecordOf(Device);
  Count := Request.Length;
  if (Count = 0) or (Count > WriteLimit) then
    Exit(ErrorInvalidArgument);
  CopyMemory(@Text[0], Request.Buffer, Count);
  Text[Count] := #0;
  Split := 0;
  while (Split < Count) and (Text[Split] <> ' ') and (Text[Split] <> #10) do
    Inc(Split);
  Text[Split] := #0;
  Result := ErrorInvalidArgument;
  AcquireMutex(Record_^.Lock);
  if Record_^.Live then
  begin
    Found := -1;
    for Index := 0 to Record_^.Views.Count - 1 do
      if Record_^.Views.Writable[Index] and TextIsEqual(Record_^.Views.Names[Index], @Text[0]) then
        Found := Index;
    if (Found >= 0) and (Split + 1 < Count) and Assigned(Record_^.Views.Write) then
    begin
      Answer := Record_^.Views.Write(Record_^.Views.Context, Found, @Text[Split + 1], Count - Split - 1);
      if Answer >= 0 then
      begin
        Request.Information := Count;
        Result := ErrorNone;
      end
      else if Answer = -1 then
        Result := ErrorNotPermitted
      else if Answer = -95 then
        Result := ErrorUnsupported
      else if Answer = -16 then
        Result := ErrorBusy;
    end
    else if Found < 0 then
      Result := ErrorNotFound;
  end
  else
    Result := ErrorNoDevice;
  ReleaseMutex(Record_^.Lock);
end;

procedure PrepareFiles;
var
  Dispatch: TDispatchTable;
  Index: LongInt;
begin
  if FilesReady then
    Exit;
  FilesReady := True;
  InitializeMutex(FilesLock);
  for Index := 0 to MaximumFiles - 1 do
    InitializeMutex(Files[Index].Lock);
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenDiagnostic;
  Dispatch[IoFunctionClose] := @CloseDiagnostic;
  Dispatch[IoFunctionRead] := @ReadDiagnostic;
  Dispatch[IoFunctionWrite] := @WriteDiagnostic;
  Driver := CreateDriver('diagnostics', Dispatch);
end;

function CreateDiagnosticFile(Name: PChar; constref Views: TDiagnosticViews): PDiagnosticFile;
var
  Index: LongInt;
  Record_: PFileRecord;
begin
  Result := nil;
  PrepareFiles;
  if Driver = nil then
    Exit;
  AcquireMutex(FilesLock);
  Record_ := nil;
  { A file made again (a driver's restart) gets its record back. }
  for Index := 0 to MaximumFiles - 1 do
    if Files[Index].Used and not Files[Index].Live and TextIsEqual(@Files[Index].Name[0], Name) then
      Record_ := @Files[Index];
  if Record_ = nil then
    for Index := 0 to MaximumFiles - 1 do
      if not Files[Index].Used then
      begin
        Record_ := @Files[Index];
        Break;
      end;
  if Record_ <> nil then
  begin
    AcquireMutex(Record_^.Lock);
    Record_^.Views := Views;
    Record_^.Live := True;
    ReleaseMutex(Record_^.Lock);
    if not Record_^.Used then
    begin
      CopyText(@Record_^.Name[0], Name, SizeOf(Record_^.Name));
      Record_^.Device := CreateDevice(Driver, @Record_^.Name[0], DeviceKindCharacter, RootReadWrite, 0);
      if Record_^.Device = nil then
      begin
        Record_^.Live := False;
        Record_ := nil;
      end
      else
      begin
        Record_^.Device^.Extension := Record_;
        Record_^.Used := True;
      end;
    end;
  end;
  ReleaseMutex(FilesLock);
  if Record_ = nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('devices');
    DebugWrite('could not create /dev/');
    DebugWriteLine(Name);
    DebugEndMessage;
    Exit;
  end;
  Result := Record_;
end;

procedure RemoveDiagnosticFile(var DiagnosticFile: PDiagnosticFile);
var
  Record_: PFileRecord;
begin
  Record_ := PFileRecord(DiagnosticFile);
  DiagnosticFile := nil;
  if Record_ = nil then
    Exit;
  { The device stays listed (its record is reused when the driver
    makes the file again); a routine under way ends first. }
  AcquireMutex(Record_^.Lock);
  Record_^.Live := False;
  Record_^.Views.Render := nil;
  Record_^.Views.Write := nil;
  Record_^.Views.Context := nil;
  Record_^.Views.Count := 0;
  ReleaseMutex(Record_^.Lock);
end;

end.
