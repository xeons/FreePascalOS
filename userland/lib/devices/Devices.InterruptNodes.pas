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
  The interrupt sources (HardwareDataInterruptSource): each vector in
  use, what kind of line it is, how many interrupts came, and whose
  handlers it has; each owner's node gets the vector as a resource with
  its count, which is what By resource lists and the interrupt rates
  come from (two readings a moment apart).
}
unit Devices.InterruptNodes;

{$mode objfpc}{$H+}

interface

uses
  Devices.Model,
  Devices.HardwareReader;

procedure AddInterruptSources(Tree: TDeviceTree; Reader: THardwareReader);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Devices.PciNodes,
  Devices.PlatformNodes;

function TextOf(const Characters: array of Char): string;
begin
  SetString(Result, PChar(@Characters[0]), StrLen(PChar(@Characters[0])));
end;

function KindText(constref Source: TAbiInterruptSource): string;
begin
  case Source.Kind of
    InterruptSourceIsaIrq: Result := 'IRQ ' + IntToStr(Source.Number);
    InterruptSourceGlobal: Result := 'GSI ' + IntToStr(Source.Number);
    InterruptSourceMessage: Result := 'message';
    InterruptSourceSystem: Result := 'system';
  else
    Result := 'kind ' + IntToStr(Source.Kind);
  end;
end;

{ The interrupt resource Node already has for Number (from its _CRS),
  or a new one. }
function ResourceFor(Node: TDeviceNode; constref Source: TAbiInterruptSource): TDeviceResource;
var
  Index: Integer;
  Resource: TDeviceResource;
begin
  if Source.Kind in [InterruptSourceIsaIrq, InterruptSourceGlobal] then
    for Index := 0 to Node.ResourceCount - 1 do
    begin
      Resource := Node.Resources[Index];
      if (Resource.Kind = ResourceInterrupt) and (Resource.Count < 0) and (Resource.Start = Source.Number) then
        Exit(Resource);
    end;
  Result := Node.AddResource(ResourceInterrupt, Source.Number, 1, True, '');
end;

procedure AddInterruptSources(Tree: TDeviceTree; Reader: THardwareReader);
var
  Index: QWord;
  Raw: TAbiInterruptSource;
  Source: TInterruptSource;
  OwnerIndex: Integer;
  Owner: TAbiInterruptOwner;
  Node: TDeviceNode;
  Resource: TDeviceResource;
  Text: string;
begin
  Index := 0;
  while (Index < 256) and (Reader.ReadRecord(HardwareDataInterruptSource, Index, Raw, SizeOf(Raw)) = ErrorNone) do
  begin
    Source := Tree.AddInterrupt;
    Source.Vector := Raw.Vector;
    Source.KindText := KindText(Raw);
    Source.Number := Raw.Number;
    Source.IsMessage := Raw.Kind = InterruptSourceMessage;
    Source.IsSystem := Raw.Kind = InterruptSourceSystem;
    Source.TargetProcessor := Raw.TargetProcessor;
    Source.LevelTriggered := (Raw.Flags and InterruptLevelTriggered) <> 0;
    Source.ActiveLow := (Raw.Flags and InterruptActiveLow) <> 0;
    Source.Count := Raw.Count;
    SetLength(Source.Owners, 0);
    for OwnerIndex := 0 to Integer(Raw.OwnerCount) - 1 do
    begin
      if OwnerIndex >= InterruptSourceOwners then
        Break;
      Owner := Raw.Owners[OwnerIndex];
      Node := nil;
      case Owner.Kind of
        InterruptOwnerPci: Node := FindPciNode(Tree, Owner.Segment, Owner.Id);
        InterruptOwnerPlatform: Node := FindPlatformNode(Tree, Owner.Id);
      end;
      case Owner.Kind of
        InterruptOwnerPci: Text := Format('PCI %.4x:%.2x:%.2x.%d', [Owner.Segment, Owner.Id shr 8,
          (Owner.Id shr 3) and $1F, Owner.Id and 7]);
        InterruptOwnerPlatform: Text := 'platform device ' + IntToStr(Owner.Id);
        InterruptOwnerNamed: Text := TextOf(Owner.Name);
      else
        Text := 'not known';
      end;
      SetLength(Source.Owners, Length(Source.Owners) + 1);
      Source.Owners[High(Source.Owners)].Node := Node;
      Source.Owners[High(Source.Owners)].Text := Text;
      if Node <> nil then
      begin
        Resource := ResourceFor(Node, Raw);
        Resource.Count := Raw.Count;
        Resource.Description := Format('%s, vector %.2xh', [Source.KindText, Raw.Vector]);
        if Source.LevelTriggered then
          Resource.Description := Resource.Description + ', level'
        else if not Source.IsMessage then
          Resource.Description := Resource.Description + ', edge';
        if Raw.OwnerCount > 1 then
          Resource.Description := Resource.Description + Format(', shared by %d', [Raw.OwnerCount]);
      end;
    end;
    Inc(Index);
  end;
end;

end.
