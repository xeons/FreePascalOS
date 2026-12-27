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
  wmi-bmof: the WMI block of the embedded binary MOF
  (05901221-D566-11D1-B2F0-00A0C9062910, Linux 7.3.7's wmi-bmof.c):
  its probe queries instance 0 (WQxx) and keeps it (any object that
  unmarshals, as wmidev_query_block with no minimum size); it binds every such block (no_singleton). Here the size is
  shown as the node's property wmi.bmof-bytes (Linux offers the bytes
  as the bmof file to root; nothing here reads them yet).
}
unit Drivers.WmiBinaryMof;

{$mode objfpc}

interface

procedure RegisterWmiBinaryMofDriver;

implementation

uses
  Io.DeviceNodes,
  Drivers.WmiBlocks,
  Debug.Output;

const
  BinaryMofGuid = '05901221-D566-11D1-B2F0-00A0C9062910';

function ProbeBinaryMof(Block: PWmiBlock; out Context: Pointer): Boolean;
var
  Data: TWmiData;
  Bytes: Int64;
begin
  Context := nil;
  { wmidev_query_block with no minimum size: any object that
    unmarshals (an integer, a string, a buffer, a package of those). }
  Result := WmiQueryBlock(Block, 0, Data) and (Data.Kind <> WmiDataNone);
  if not Result then
  begin
    DebugWriteLine('[wmi-bmof] the binary MOF block could not be queried');
    Exit;
  end;
  Bytes := WmiUnmarshalledLength(Data);
  if Bytes < 0 then
    Bytes := Data.Length;
  if Block^.Node <> nil then
    SetNodeIntegerProperty(Block^.Node, 'wmi.bmof-bytes', Bytes);
  DebugBeginMessage;
  DebugWriteTag('wmi-bmof');
  DebugWrite('binary MOF of ');
  DebugWriteDecimal(Bytes);
  DebugWriteLine(' bytes');
  DebugEndMessage;
end;

const
  BinaryMofGuids: array[0..1] of PChar = (BinaryMofGuid, nil);
  BinaryMofDriver: TWmiDriver = (Name: 'wmi-bmof'; Guids: @BinaryMofGuids[0]; Probe: @ProbeBinaryMof; Remove: nil;
    Notify: nil; NoSingleton: True);

procedure RegisterWmiBinaryMofDriver;
begin
  RegisterWmiDriver(BinaryMofDriver);
end;

end.
