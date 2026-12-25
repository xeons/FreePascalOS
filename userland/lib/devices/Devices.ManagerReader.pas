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
  Where the device manager back end reads from: /dev/devices
  (Devices.ManagerKernel), or a recording of it (a "devices" folder in a
  devices record folder), which is how the host tests feed the records
  of shared/Abi.Devices.inc to the library.

  The reader answers the control requests of /dev/devices with the same
  records and the same paging, so the code above it (Devices.ManagerNodes,
  Devices.EventStream) is the same for both. A recording holds:

    info.bin                 TAbiDevicesSnapshotInfo
    nodes.bin                every TAbiDeviceNodeSummary, in order
    node-ID-PART.bin         a part of node ID (TAbiDeviceIdentity...)
    drivers.bin              every TAbiDeviceDriverSummary
    driver-NAME.bin          TAbiDeviceDriverMatches
    timeline.bin             the kernel's ring of events (TAbiDeviceEvent)
    queue.bin                what this open's queue gives read() in turn
    classes.bin              every TAbiClassDeviceSummary, in order
    class-ID.bin             class device ID's TAbiClassAttribute records

  Every file is read when asked, so a test may change them between two
  requests (a device plugged in, the generation gone up).
}
unit Devices.ManagerReader;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  Abi.SystemCalls;

type
  TDeviceEventArray = array of TAbiDeviceEvent;

  TDeviceManagerReader = class
  public
    { A control request of /dev/devices (ControlDevices*, 800-806) with
      its record in Data (Size bytes, in and out). ErrorNone or an
      error code. }
    function Control(Code: QWord; var Data; Size: QWord): LongInt; virtual; abstract;
    { The events this open's queue holds now (none: an empty array);
      never waits. ErrorNone or an error code. }
    function ReadQueuedEvents(out Events: TDeviceEventArray): LongInt; virtual; abstract;
    { Waits up to Milliseconds for queued events; True if some wait. }
    function WaitForEvents(Milliseconds: Int64): Boolean; virtual; abstract;
    { Looks for devices behind the hot plug ports again (root only):
      how many functions arrived in Arrived. }
    function Rescan(BusNode: QWord; out Arrived: Int64): LongInt; virtual; abstract;
    function Name: string; virtual; abstract;
  end;

  TRecordedDeviceManagerReader = class(TDeviceManagerReader)
  private
    FFolder: string;
    FQueuePosition: Integer;
    function LoadFile(const FileName: string; out Bytes: TBytes): Boolean;
    function Generation: QWord;
    function ListNodes(var List: TAbiDevicesNodeList): LongInt;
    function DescribeNode(var Data; Size: QWord): LongInt;
    function ListDrivers(var List: TAbiDevicesDriverList): LongInt;
    function DescribeDriver(var Matches: TAbiDeviceDriverMatches): LongInt;
    function ReadTimeline(var Page: TAbiDevicesEventPage): LongInt;
    function ListClassDevices(var List: TAbiClassDeviceList): LongInt;
    function DescribeClassDevice(var Page: TAbiClassDeviceAttributes): LongInt;
  public
    { Folder: the recording's "devices" folder. }
    constructor Create(const Folder: string);
    function Control(Code: QWord; var Data; Size: QWord): LongInt; override;
    function ReadQueuedEvents(out Events: TDeviceEventArray): LongInt; override;
    function WaitForEvents(Milliseconds: Int64): Boolean; override;
    function Rescan(BusNode: QWord; out Arrived: Int64): LongInt; override;
    function Name: string; override;
  end;

const
  DeviceManagerFolderName = 'devices';

{ The part's record size (TAbiDeviceIdentity for DevicePartIdentity...),
  0 for no such part. }
function DevicePartSize(Part: LongWord): QWord;
{ The file name of a node's part in a recording. }
function RecordedPartName(NodeId: QWord; Part: LongWord): string;
function RecordedDriverName(const DriverName: string): string;
{ Writes what Reader gives into Folder/devices (made if missing): the
  number of records written. }
function RecordDeviceManager(Reader: TDeviceManagerReader; const Folder: string): Integer;
{ Text of a fixed field of a record. }
function FieldText(const Field: array of Char): string;
procedure SetFieldText(var Field: array of Char; const Text: string);

implementation

{$include PendingControlAbi.inc}

const
  InfoName = 'info.bin';
  NodesName = 'nodes.bin';
  DriversName = 'drivers.bin';
  TimelineName = 'timeline.bin';
  QueueName = 'queue.bin';
  ClassesName = 'classes.bin';
  { Lists longer than this are cut (a damaged recording, a loop). }
  MaximumPages = 1024;

function FieldText(const Field: array of Char): string;
var
  Count: Integer;
begin
  Count := 0;
  while (Count <= High(Field)) and (Field[Count] <> #0) do
    Inc(Count);
  SetString(Result, PChar(@Field[0]), Count);
end;

procedure SetFieldText(var Field: array of Char; const Text: string);
var
  Index: Integer;
begin
  FillChar(Field[0], Length(Field), 0);
  for Index := 1 to Length(Text) do
    if Index <= High(Field) then
      Field[Index - 1] := Text[Index];
end;

function DevicePartSize(Part: LongWord): QWord;
begin
  case Part of
    DevicePartIdentity: Result := SizeOf(TAbiDeviceIdentity);
    DevicePartIdentifiers: Result := SizeOf(TAbiDeviceIdentifiers);
    DevicePartProperties: Result := SizeOf(TAbiDeviceProperties);
    DevicePartBinding: Result := SizeOf(TAbiDeviceBinding);
    DevicePartResources: Result := SizeOf(TAbiDeviceResources);
    DevicePartDependencies: Result := SizeOf(TAbiDeviceDependencies);
    DevicePartHistory: Result := SizeOf(TAbiDeviceHistory);
    DevicePartLedger: Result := SizeOf(TAbiDeviceLedger);
    DevicePartAssembly: Result := SizeOf(TAbiDeviceAssembly);
    DevicePartPower: Result := SizeOf(TAbiDevicePower);
    DevicePartCounters: Result := SizeOf(TAbiDeviceCounters);
  else
    Result := 0;
  end;
end;

function RecordedPartName(NodeId: QWord; Part: LongWord): string;
begin
  Result := Format('node-%d-%d.bin', [NodeId, Part]);
end;

function RecordedDriverName(const DriverName: string): string;
begin
  Result := 'driver-' + DriverName + '.bin';
end;

{ TRecordedDeviceManagerReader }

constructor TRecordedDeviceManagerReader.Create(const Folder: string);
begin
  inherited Create;
  FFolder := IncludeTrailingPathDelimiter(Folder);
end;

function TRecordedDeviceManagerReader.Name: string;
begin
  Result := 'a recording of /dev/devices in ' + ExcludeTrailingPathDelimiter(FFolder);
end;

function TRecordedDeviceManagerReader.LoadFile(const FileName: string; out Bytes: TBytes): Boolean;
var
  Stream: TFileStream;
begin
  Bytes := nil;
  if not FileExists(FFolder + FileName) then
    Exit(False);
  try
    Stream := TFileStream.Create(FFolder + FileName, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Bytes, Stream.Size);
      if Length(Bytes) > 0 then
        Stream.ReadBuffer(Bytes[0], Length(Bytes));
    finally
      Stream.Free;
    end;
    Result := True;
  except
    on EStreamError do
      Result := False;
  end;
end;

function TRecordedDeviceManagerReader.Generation: QWord;
var
  Bytes: TBytes;
  Info: TAbiDevicesSnapshotInfo;
begin
  Result := 0;
  if LoadFile(InfoName, Bytes) and (Length(Bytes) >= SizeOf(Info)) then
  begin
    Move(Bytes[0], Info, SizeOf(Info));
    Result := Info.Generation;
  end;
end;

function TRecordedDeviceManagerReader.ListNodes(var List: TAbiDevicesNodeList): LongInt;
var
  Bytes: TBytes;
  Summary: TAbiDeviceNodeSummary;
  Index: Integer;
begin
  if not LoadFile(NodesName, Bytes) then
    Exit(ErrorNotFound);
  List.Generation := Generation;
  List.Count := 0;
  List.More := 0;
  for Index := 0 to Length(Bytes) div SizeOf(Summary) - 1 do
  begin
    Move(Bytes[Index * SizeOf(Summary)], Summary, SizeOf(Summary));
    if (Summary.Id <= List.AfterNode) or ((List.Parent <> 0) and (Summary.ParentId <> List.Parent)) then
      Continue;
    if List.Count >= DevicesNodePageSize then
    begin
      List.More := 1;
      Break;
    end;
    List.Nodes[List.Count] := Summary;
    Inc(List.Count);
  end;
  Result := ErrorNone;
end;

function TRecordedDeviceManagerReader.DescribeNode(var Data; Size: QWord): LongInt;
var
  Header: TAbiDevicePartHeader;
  Bytes: TBytes;
begin
  if Size < SizeOf(Header) then
    Exit(ErrorInvalidArgument);
  Move(Data, Header, SizeOf(Header));
  if (DevicePartSize(Header.Part) = 0) or (Size <> DevicePartSize(Header.Part)) then
    Exit(ErrorInvalidArgument);
  if not LoadFile(RecordedPartName(Header.NodeId, Header.Part), Bytes) then
    Exit(ErrorNotFound);
  FillChar(Data, Size, 0);
  if QWord(Length(Bytes)) < Size then
    Move(Bytes[0], Data, Length(Bytes))
  else
    Move(Bytes[0], Data, Size);
  Header.Generation := Generation;
  Move(Header, Data, SizeOf(Header));
  Result := ErrorNone;
end;

function TRecordedDeviceManagerReader.ListDrivers(var List: TAbiDevicesDriverList): LongInt;
var
  Bytes: TBytes;
  Index: Integer;
  Total: Integer;
begin
  if not LoadFile(DriversName, Bytes) then
    Exit(ErrorNotFound);
  Total := Length(Bytes) div SizeOf(TAbiDeviceDriverSummary);
  List.Generation := Generation;
  List.Count := 0;
  List.More := 0;
  Index := List.AfterIndex;
  while (Index < Total) and (List.Count < DevicesDriverPageSize) do
  begin
    Move(Bytes[Index * SizeOf(TAbiDeviceDriverSummary)], List.Drivers[List.Count], SizeOf(TAbiDeviceDriverSummary));
    Inc(List.Count);
    Inc(Index);
  end;
  List.Next := Index;
  if Index < Total then
    List.More := 1;
  Result := ErrorNone;
end;

function TRecordedDeviceManagerReader.DescribeDriver(var Matches: TAbiDeviceDriverMatches): LongInt;
var
  Bytes: TBytes;
  DriverName: string;
begin
  DriverName := FieldText(Matches.Name);
  if (DriverName = '') or not LoadFile(RecordedDriverName(DriverName), Bytes) then
    Exit(ErrorNotFound);
  FillChar(Matches, SizeOf(Matches), 0);
  if Length(Bytes) < SizeOf(Matches) then
    Move(Bytes[0], Matches, Length(Bytes))
  else
    Move(Bytes[0], Matches, SizeOf(Matches));
  SetFieldText(Matches.Name, DriverName);
  Result := ErrorNone;
end;

function TRecordedDeviceManagerReader.ReadTimeline(var Page: TAbiDevicesEventPage): LongInt;
var
  Bytes: TBytes;
  Event: TAbiDeviceEvent;
  Index: Integer;
begin
  Page.Generation := Generation;
  Page.Count := 0;
  Page.Lost := 0;
  if not LoadFile(TimelineName, Bytes) then
    Exit(ErrorNone);
  for Index := 0 to Length(Bytes) div SizeOf(Event) - 1 do
  begin
    Move(Bytes[Index * SizeOf(Event)], Event, SizeOf(Event));
    if Event.Sequence <= Page.AfterSequence then
      Continue;
    if (Page.Count = 0) and (Event.Sequence > Page.AfterSequence + 1) then
      Page.Lost := Event.Sequence - Page.AfterSequence - 1;
    if Page.Count >= DevicesEventPageSize then
      Break;
    Page.Events[Page.Count] := Event;
    Inc(Page.Count);
  end;
  Result := ErrorNone;
end;

function TRecordedDeviceManagerReader.Control(Code: QWord; var Data; Size: QWord): LongInt;
var
  Bytes: TBytes;
begin
  case Code of
    ControlDevicesGetSnapshotInfo:
      begin
        if Size <> SizeOf(TAbiDevicesSnapshotInfo) then
          Exit(ErrorInvalidArgument);
        if not LoadFile(InfoName, Bytes) or (Length(Bytes) < SizeOf(TAbiDevicesSnapshotInfo)) then
          Exit(ErrorNotFound);
        Move(Bytes[0], Data, Size);
        Result := ErrorNone;
      end;
    ControlDevicesListNodes:
      if Size <> SizeOf(TAbiDevicesNodeList) then
        Result := ErrorInvalidArgument
      else
        Result := ListNodes(TAbiDevicesNodeList(Data));
    ControlDevicesDescribeNode:
      Result := DescribeNode(Data, Size);
    ControlDevicesListDrivers:
      if Size <> SizeOf(TAbiDevicesDriverList) then
        Result := ErrorInvalidArgument
      else
        Result := ListDrivers(TAbiDevicesDriverList(Data));
    ControlDevicesDescribeDriver:
      if Size <> SizeOf(TAbiDeviceDriverMatches) then
        Result := ErrorInvalidArgument
      else
        Result := DescribeDriver(TAbiDeviceDriverMatches(Data));
    ControlDevicesReadEvents:
      if Size <> SizeOf(TAbiDevicesEventPage) then
        Result := ErrorInvalidArgument
      else
        Result := ReadTimeline(TAbiDevicesEventPage(Data));
    ControlDevicesSetEventFilter:
      Result := ErrorNone;
    ControlDevicesListClassDevices:
      if Size <> SizeOf(TAbiClassDeviceList) then
        Result := ErrorInvalidArgument
      else
        Result := ListClassDevices(TAbiClassDeviceList(Data));
    ControlDevicesDescribeClassDevice:
      if Size <> SizeOf(TAbiClassDeviceAttributes) then
        Result := ErrorInvalidArgument
      else
        Result := DescribeClassDevice(TAbiClassDeviceAttributes(Data));
  else
    Result := ErrorInvalidArgument;
  end;
end;

function TRecordedDeviceManagerReader.ListClassDevices(var List: TAbiClassDeviceList): LongInt;
var
  Bytes: TBytes;
  Index: Integer;
  Total: Integer;
  Summary: TAbiClassDeviceSummary;
begin
  List.Generation := Generation;
  List.Count := 0;
  List.More := 0;
  if not LoadFile(ClassesName, Bytes) then
    Exit(ErrorNone);
  Total := Length(Bytes) div SizeOf(TAbiClassDeviceSummary);
  for Index := 0 to Total - 1 do
  begin
    Move(Bytes[Index * SizeOf(TAbiClassDeviceSummary)], Summary, SizeOf(Summary));
    if (Summary.Id <= List.AfterId) or ((List.ClassKind <> 0) and (Summary.ClassKind <> List.ClassKind)) or
       ((List.NodeId <> 0) and (Summary.NodeId <> List.NodeId)) then
      Continue;
    if List.Count = ClassDevicePageSize then
    begin
      List.More := 1;
      Break;
    end;
    List.Devices[List.Count] := Summary;
    Inc(List.Count);
  end;
  Result := ErrorNone;
end;

function TRecordedDeviceManagerReader.DescribeClassDevice(var Page: TAbiClassDeviceAttributes): LongInt;
var
  Bytes: TBytes;
  Index: Integer;
  Total: Integer;
  Summary: TAbiClassDeviceSummary;
  Found: Boolean;
begin
  if not LoadFile(ClassesName, Bytes) then
    Exit(ErrorNotFound);
  Found := False;
  for Index := 0 to Length(Bytes) div SizeOf(TAbiClassDeviceSummary) - 1 do
  begin
    Move(Bytes[Index * SizeOf(TAbiClassDeviceSummary)], Summary, SizeOf(Summary));
    if Summary.Id = Page.Id then
    begin
      Page.Device := Summary;
      Found := True;
    end;
  end;
  if not Found then
    Exit(ErrorNotFound);
  Page.Count := 0;
  Page.More := 0;
  if LoadFile(Format('class-%d.bin', [Page.Id]), Bytes) then
  begin
    Total := Length(Bytes) div SizeOf(TAbiClassAttribute);
    Index := Page.Skip;
    while (Index < Total) and (Page.Count < ClassAttributePageSize) do
    begin
      Move(Bytes[Index * SizeOf(TAbiClassAttribute)], Page.Attributes[Page.Count], SizeOf(TAbiClassAttribute));
      Inc(Page.Count);
      Inc(Index);
    end;
    if Index < Total then
      Page.More := 1;
  end;
  Result := ErrorNone;
end;

function TRecordedDeviceManagerReader.ReadQueuedEvents(out Events: TDeviceEventArray): LongInt;
var
  Bytes: TBytes;
  Total: Integer;
  Index: Integer;
begin
  Events := nil;
  Result := ErrorNone;
  if not LoadFile(QueueName, Bytes) then
    Exit;
  Total := Length(Bytes) div SizeOf(TAbiDeviceEvent);
  if FQueuePosition >= Total then
    Exit;
  SetLength(Events, Total - FQueuePosition);
  for Index := 0 to High(Events) do
    Move(Bytes[(FQueuePosition + Index) * SizeOf(TAbiDeviceEvent)], Events[Index], SizeOf(TAbiDeviceEvent));
  FQueuePosition := Total;
end;

function TRecordedDeviceManagerReader.WaitForEvents(Milliseconds: Int64): Boolean;
var
  Bytes: TBytes;
begin
  Result := LoadFile(QueueName, Bytes) and (Length(Bytes) div SizeOf(TAbiDeviceEvent) > FQueuePosition);
end;

function TRecordedDeviceManagerReader.Rescan(BusNode: QWord; out Arrived: Int64): LongInt;
begin
  Arrived := 0;
  Result := ErrorUnsupported;
end;

{ Recording }

function SaveBytes(const Path: string; const Data; Count: Integer): Boolean;
var
  Stream: TFileStream;
begin
  try
    Stream := TFileStream.Create(Path, fmCreate);
    try
      if Count > 0 then
        Stream.WriteBuffer(Data, Count);
    finally
      Stream.Free;
    end;
    Result := True;
  except
    on EStreamError do
      Result := False;
  end;
end;

procedure AppendBytes(Stream: TStream; const Data; Count: Integer);
begin
  Stream.WriteBuffer(Data, Count);
end;

function RecordNodes(Reader: TDeviceManagerReader; const Path: string): Integer;
var
  List: TAbiDevicesNodeList;
  Stream: TFileStream;
  Index: Integer;
  Part: LongWord;
  Buffer: TBytes;
  Pages: Integer;
begin
  Result := 0;
  Stream := TFileStream.Create(Path + NodesName, fmCreate);
  try
    List := Default(TAbiDevicesNodeList);
    Pages := 0;
    repeat
      if Reader.Control(ControlDevicesListNodes, List, SizeOf(List)) <> ErrorNone then
        Break;
      for Index := 0 to Integer(List.Count) - 1 do
      begin
        AppendBytes(Stream, List.Nodes[Index], SizeOf(TAbiDeviceNodeSummary));
        Inc(Result);
        for Part := DevicePartIdentity to DevicePartCounters do
        begin
          if Part = DevicePartLedger then
            Continue;
          SetLength(Buffer, DevicePartSize(Part));
          FillChar(Buffer[0], Length(Buffer), 0);
          PAbiDevicePartHeader(@Buffer[0])^.NodeId := List.Nodes[Index].Id;
          PAbiDevicePartHeader(@Buffer[0])^.Part := Part;
          if Reader.Control(ControlDevicesDescribeNode, Buffer[0], Length(Buffer)) = ErrorNone then
            if SaveBytes(Path + RecordedPartName(List.Nodes[Index].Id, Part), Buffer[0], Length(Buffer)) then
              Inc(Result);
        end;
      end;
      if List.Count > 0 then
        List.AfterNode := List.Nodes[List.Count - 1].Id;
      Inc(Pages);
    until (List.More = 0) or (List.Count = 0) or (Pages >= MaximumPages);
  finally
    Stream.Free;
  end;
end;

function RecordDrivers(Reader: TDeviceManagerReader; const Path: string): Integer;
var
  List: TAbiDevicesDriverList;
  Matches: TAbiDeviceDriverMatches;
  Stream: TFileStream;
  Index: Integer;
  Pages: Integer;
begin
  Result := 0;
  Stream := TFileStream.Create(Path + DriversName, fmCreate);
  try
    List := Default(TAbiDevicesDriverList);
    Pages := 0;
    repeat
      if Reader.Control(ControlDevicesListDrivers, List, SizeOf(List)) <> ErrorNone then
        Break;
      for Index := 0 to Integer(List.Count) - 1 do
      begin
        AppendBytes(Stream, List.Drivers[Index], SizeOf(TAbiDeviceDriverSummary));
        Inc(Result);
        Matches := Default(TAbiDeviceDriverMatches);
        Matches.Name := List.Drivers[Index].Name;
        if Reader.Control(ControlDevicesDescribeDriver, Matches, SizeOf(Matches)) = ErrorNone then
          if SaveBytes(Path + RecordedDriverName(FieldText(List.Drivers[Index].Name)), Matches, SizeOf(Matches)) then
            Inc(Result);
      end;
      List.AfterIndex := List.Next;
      Inc(Pages);
    until (List.More = 0) or (List.Count = 0) or (Pages >= MaximumPages);
  finally
    Stream.Free;
  end;
end;

function RecordTimeline(Reader: TDeviceManagerReader; const Path: string): Integer;
var
  Page: TAbiDevicesEventPage;
  Stream: TFileStream;
  Index: Integer;
  Pages: Integer;
begin
  Result := 0;
  Stream := TFileStream.Create(Path + TimelineName, fmCreate);
  try
    Page := Default(TAbiDevicesEventPage);
    Pages := 0;
    repeat
      if Reader.Control(ControlDevicesReadEvents, Page, SizeOf(Page)) <> ErrorNone then
        Break;
      for Index := 0 to Integer(Page.Count) - 1 do
        AppendBytes(Stream, Page.Events[Index], SizeOf(TAbiDeviceEvent));
      Inc(Result, Page.Count);
      if Page.Count > 0 then
        Page.AfterSequence := Page.Events[Page.Count - 1].Sequence;
      Inc(Pages);
    until (Page.Count = 0) or (Pages >= MaximumPages);
  finally
    Stream.Free;
  end;
end;

{ classes.bin and each device's class-ID.bin. }
function RecordClassDevices(Reader: TDeviceManagerReader; const Path: string): Integer;
var
  List: TAbiClassDeviceList;
  Page: TAbiClassDeviceAttributes;
  Summaries: array of TAbiClassDeviceSummary;
  Attributes: array of TAbiClassAttribute;
  Index, Pages, Count: Integer;
begin
  Result := 0;
  Summaries := nil;
  List := Default(TAbiClassDeviceList);
  Pages := 0;
  repeat
    if Reader.Control(ControlDevicesListClassDevices, List, SizeOf(List)) <> ErrorNone then
      Exit;
    for Index := 0 to Integer(List.Count) - 1 do
    begin
      SetLength(Summaries, Length(Summaries) + 1);
      Summaries[High(Summaries)] := List.Devices[Index];
    end;
    if List.Count > 0 then
      List.AfterId := List.Devices[List.Count - 1].Id;
    Inc(Pages);
  until (List.More = 0) or (List.Count = 0) or (Pages > MaximumPages);
  if Length(Summaries) = 0 then
    Exit;
  if SaveBytes(Path + ClassesName, Summaries[0], Length(Summaries) * SizeOf(TAbiClassDeviceSummary)) then
    Inc(Result);
  for Index := 0 to High(Summaries) do
  begin
    Attributes := nil;
    Count := 0;
    Pages := 0;
    repeat
      Page := Default(TAbiClassDeviceAttributes);
      Page.Id := Summaries[Index].Id;
      Page.Skip := Count;
      if Reader.Control(ControlDevicesDescribeClassDevice, Page, SizeOf(Page)) <> ErrorNone then
        Break;
      SetLength(Attributes, Count + Integer(Page.Count));
      if Page.Count > 0 then
        Move(Page.Attributes[0], Attributes[Count], Page.Count * SizeOf(TAbiClassAttribute));
      Inc(Count, Page.Count);
      Inc(Pages);
    until (Page.More = 0) or (Page.Count = 0) or (Pages > MaximumPages);
    if (Count > 0) and SaveBytes(Path + Format('class-%d.bin', [Summaries[Index].Id]), Attributes[0],
      Count * SizeOf(TAbiClassAttribute)) then
      Inc(Result);
  end;
end;

function RecordDeviceManager(Reader: TDeviceManagerReader; const Folder: string): Integer;
var
  Path: string;
  Info: TAbiDevicesSnapshotInfo;
begin
  Result := 0;
  Path := IncludeTrailingPathDelimiter(IncludeTrailingPathDelimiter(Folder) + DeviceManagerFolderName);
  ForceDirectories(Path);
  Info := Default(TAbiDevicesSnapshotInfo);
  if Reader.Control(ControlDevicesGetSnapshotInfo, Info, SizeOf(Info)) <> ErrorNone then
    Exit;
  if SaveBytes(Path + InfoName, Info, SizeOf(Info)) then
    Inc(Result);
  Inc(Result, RecordNodes(Reader, Path));
  Inc(Result, RecordDrivers(Reader, Path));
  Inc(Result, RecordTimeline(Reader, Path));
  Inc(Result, RecordClassDevices(Reader, Path));
end;

end.
