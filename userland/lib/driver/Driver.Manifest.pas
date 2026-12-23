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
  A driver package's manifest (/lib/drivers/NAME/driver.toml:
  docs/architecture/driver-framework-user-mode.md, "A driver package"),
  read by the driver service into the driver index's entry
  (TAbiDriverServiceDriver, DriverServiceRegisterDriver).

  The TOML read is the subset manifests use: key = value lines (strings,
  integers, booleans, one-line arrays of strings), [table] and
  [[array of tables]] headers, comments. Of the manifest:

    name, version            the driver's (name = its package's folder)
    mode = ["user", ...]     "user" alone: user mode only; with
                             "kernel": dual mode, the first the default
    memory-limit = "32M"     the host's limit (K, M, G)
    test = true              a test driver: taken only with
                             driver.test=usb
    [publishes] classes      "keyboard-light", "gamepad", "camera", "serial",
                             "service" (a user-mode class service's
                             driver), "test"
    [service] port = "NAME"  the class service's port the driver service
                             connects the host to (DriverClassService)
    [[match]]                each a table of conditions, all to hold:
      bus = "usb"
      id = ["usb:v045Ep028E", "usb:v32AC"]   any of them (vendor and
                             product, or the vendor alone)
      class = "03/00/00"     the interface's class, subclass, protocol
                             ("*" for any of them)
      device-class = "FF/FF/FF"
      interface = 1          the interface's number
      release = "0100-01FF"  bcdDevice range
      rank = "vendor-device" ("class", "generic", "subsystem" ...;
                             default: from the fields named)
      property.NAME = "VALUE"  one property condition

  An id list makes one index match per id (with the table's other
  conditions). Errors name the line.
}
unit Driver.Manifest;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls;

type
  EManifest = class(Exception);

  TManifestMatch = record
    Fields: TAbiDriverMatch;
  end;

  TDriverManifest = record
    Name: string;
    Version: string;
    Modes: array of string;
    MemoryLimit: QWord;
    IsTest: Boolean;
    Publishes: array of LongWord;
    Matches: array of TAbiDriverMatch;
    { [service] port: the class service's port ('' none). }
    ServicePort: string;
  end;

{ Raises EManifest on what it cannot read. }
function ParseDriverManifest(const Text: string): TDriverManifest;
function LoadDriverManifest(const Path: string): TDriverManifest;
{ The index entry (DriverIndexDualMode, DriverIndexUserMode as the first
  mode, DriverIndexTest). Raises EManifest if it does not fit. }
function ManifestToServiceEntry(const Manifest: TDriverManifest): TAbiDriverServiceDriver;
function ClassKindOfName(const Name: string): LongWord;
function ClassKindName(Kind: LongWord): string;

implementation

function ClassKindOfName(const Name: string): LongWord;
begin
  if Name = 'test' then
    Result := DriverClassTest
  else if Name = 'keyboard-light' then
    Result := DriverClassKeyboardLight
  else if Name = 'gamepad' then
    Result := DriverClassGamepad
  else if Name = 'camera' then
    Result := DriverClassCamera
  else if Name = 'serial' then
    Result := DriverClassSerial
  else if Name = 'service' then
    Result := DriverClassService
  else
    Result := 0;
end;

function ClassKindName(Kind: LongWord): string;
begin
  case Kind of
    DriverClassTest: Result := 'test';
    DriverClassKeyboardLight: Result := 'keyboard-light';
    DriverClassGamepad: Result := 'gamepad';
    DriverClassCamera: Result := 'camera';
    DriverClassSerial: Result := 'serial';
    DriverClassService: Result := 'service';
  else
    Result := 'unknown';
  end;
end;

procedure Fail(Line: LongInt; const Text: string);
begin
  raise EManifest.CreateFmt('line %d: %s', [Line, Text]);
end;

function Unquote(Line: LongInt; const Value: string): string;
begin
  if (Length(Value) < 2) or (Value[1] <> '"') or (Value[Length(Value)] <> '"') then
    Fail(Line, 'a string was expected: ' + Value);
  Result := Copy(Value, 2, Length(Value) - 2);
end;

{ ["a", "b"] }
function ParseStringArray(Line: LongInt; const Value: string): TStringArray;
var
  Inner: string;
  Parts: TStringArray;
  Index: LongInt;
begin
  Result := nil;
  if (Length(Value) < 2) or (Value[1] <> '[') or (Value[Length(Value)] <> ']') then
    Fail(Line, 'an array was expected: ' + Value);
  Inner := Trim(Copy(Value, 2, Length(Value) - 2));
  if Inner = '' then
    Exit;
  Parts := Inner.Split([',']);
  SetLength(Result, Length(Parts));
  for Index := 0 to High(Parts) do
    Result[Index] := Unquote(Line, Trim(Parts[Index]));
end;

{ A comment ends a line outside a string. }
function StripComment(const Text: string): string;
var
  Index: LongInt;
  InString: Boolean;
begin
  InString := False;
  for Index := 1 to Length(Text) do
  begin
    if Text[Index] = '"' then
      InString := not InString
    else if (Text[Index] = '#') and not InString then
      Exit(Trim(Copy(Text, 1, Index - 1)));
  end;
  Result := Trim(Text);
end;

function ParseHex(Line: LongInt; const Text: string): LongWord;
var
  Value: LongInt;
begin
  if not TryStrToInt('$' + Text, Value) then
    Fail(Line, 'a hexadecimal number was expected: ' + Text);
  Result := LongWord(Value);
end;

function ParseTriple(Line: LongInt; const Text: string; out First, Second, Third: LongWord): Boolean;
var
  Parts: TStringArray;

  function Part(const Item: string): LongWord;
  begin
    if Item = '*' then
      Result := DriverMatchAny
    else
      Result := ParseHex(Line, Item);
  end;

begin
  Parts := Text.Split(['/']);
  if Length(Parts) <> 3 then
    Fail(Line, 'class, subclass and protocol were expected: ' + Text);
  First := Part(Parts[0]);
  Second := Part(Parts[1]);
  Third := Part(Parts[2]);
  Result := True;
end;

function ParseSize(Line: LongInt; const Text: string): QWord;
var
  Number: string;
  Scale: QWord;
  Value: Int64;
begin
  Number := Text;
  Scale := 1;
  if (Number <> '') and (UpCase(Number[Length(Number)]) in ['K', 'M', 'G']) then
  begin
    case UpCase(Number[Length(Number)]) of
      'K': Scale := 1024;
      'M': Scale := 1024 * 1024;
      'G': Scale := 1024 * 1024 * 1024;
    end;
    Delete(Number, Length(Number), 1);
  end;
  if not TryStrToInt64(Number, Value) or (Value <= 0) then
    Fail(Line, 'a size was expected: ' + Text);
  Result := QWord(Value) * Scale;
end;

function RankOfName(Line: LongInt; const Name: string): LongWord;
begin
  if Name = 'generic' then
    Result := DeviceRankGenericFallback
  else if Name = 'class' then
    Result := DeviceRankClass
  else if Name = 'compatible' then
    Result := DeviceRankCompatible
  else if Name = 'vendor-device' then
    Result := DeviceRankVendorDevice
  else if Name = 'subsystem' then
    Result := DeviceRankSubsystem
  else
  begin
    Fail(Line, 'unknown rank: ' + Name);
    Result := 0;
  end;
end;

function BlankMatch: TAbiDriverMatch;
begin
  Result := Default(TAbiDriverMatch);
  Result.Bus := DeviceBusUsb;
  Result.Vendor := DriverMatchAny;
  Result.Product := DriverMatchAny;
  Result.ReleaseLow := DriverMatchAny;
  Result.ReleaseHigh := DriverMatchAny;
  Result.DeviceClass := DriverMatchAny;
  Result.DeviceSubclass := DriverMatchAny;
  Result.DeviceProtocol := DriverMatchAny;
  Result.InterfaceClass := DriverMatchAny;
  Result.InterfaceSubclass := DriverMatchAny;
  Result.InterfaceProtocol := DriverMatchAny;
  Result.InterfaceNumber := DriverMatchAny;
end;

type
  TMatchTable = record
    Fields: TAbiDriverMatch;
    Ids: TStringArray;
  end;

{ usb:vXXXX or usb:vXXXXpYYYY into Match. }
procedure ApplyId(Line: LongInt; const Id: string; var Match: TAbiDriverMatch);
var
  Rest: string;
  ProductAt: LongInt;
begin
  if Copy(Id, 1, 5) <> 'usb:v' then
    Fail(Line, 'a USB id (usb:vXXXXpYYYY) was expected: ' + Id);
  Rest := Copy(Id, 6, MaxInt);
  ProductAt := Pos('p', LowerCase(Rest));
  if ProductAt = 0 then
    Match.Vendor := ParseHex(Line, Rest)
  else
  begin
    Match.Vendor := ParseHex(Line, Copy(Rest, 1, ProductAt - 1));
    Match.Product := ParseHex(Line, Copy(Rest, ProductAt + 1, MaxInt));
  end;
end;

procedure CopyField(var Destination: array of Char; const Text: string; Line: LongInt; const What: string);
begin
  if Length(Text) >= Length(Destination) then
    Fail(Line, What + ' is too long: ' + Text);
  FillChar(Destination[0], Length(Destination), 0);
  if Text <> '' then
    Move(Text[1], Destination[0], Length(Text));
end;

procedure SetMatchKey(var Table: TMatchTable; Line: LongInt; const Key, Value: string);
var
  First, Second, Third: LongWord;
  Range: TStringArray;
  Number: LongInt;
begin
  if Key = 'bus' then
  begin
    if Unquote(Line, Value) <> 'usb' then
      Fail(Line, 'only USB matches are known');
  end
  else if Key = 'id' then
  begin
    if (Value <> '') and (Value[1] = '[') then
      Table.Ids := ParseStringArray(Line, Value)
    else
    begin
      SetLength(Table.Ids, 1);
      Table.Ids[0] := Unquote(Line, Value);
    end;
  end
  else if Key = 'class' then
  begin
    ParseTriple(Line, Unquote(Line, Value), First, Second, Third);
    Table.Fields.InterfaceClass := First;
    Table.Fields.InterfaceSubclass := Second;
    Table.Fields.InterfaceProtocol := Third;
  end
  else if Key = 'device-class' then
  begin
    ParseTriple(Line, Unquote(Line, Value), First, Second, Third);
    Table.Fields.DeviceClass := First;
    Table.Fields.DeviceSubclass := Second;
    Table.Fields.DeviceProtocol := Third;
  end
  else if Key = 'interface' then
  begin
    if not TryStrToInt(Value, Number) or (Number < 0) or (Number > 255) then
      Fail(Line, 'an interface number was expected: ' + Value);
    Table.Fields.InterfaceNumber := LongWord(Number);
  end
  else if Key = 'release' then
  begin
    Range := Unquote(Line, Value).Split(['-']);
    if Length(Range) <> 2 then
      Fail(Line, 'a release range (XXXX-YYYY) was expected: ' + Value);
    Table.Fields.ReleaseLow := ParseHex(Line, Range[0]);
    Table.Fields.ReleaseHigh := ParseHex(Line, Range[1]);
  end
  else if Key = 'rank' then
    Table.Fields.Rank := RankOfName(Line, Unquote(Line, Value))
  else if Copy(Key, 1, 9) = 'property.' then
  begin
    if Table.Fields.PropertyName[0] <> #0 then
      Fail(Line, 'one property condition a match at most');
    CopyField(Table.Fields.PropertyName, Copy(Key, 10, MaxInt), Line, 'a property name');
    CopyField(Table.Fields.PropertyValue, Unquote(Line, Value), Line, 'a property value');
  end
  else
    Fail(Line, 'unknown match key: ' + Key);
end;

function ParseDriverManifest(const Text: string): TDriverManifest;
var
  Lines: TStringList;
  LineIndex: LongInt;
  Line: string;
  Section: string;
  Equals: LongInt;
  Key: string;
  Value: string;
  Tables: array of TMatchTable;
  Index: LongInt;
  IdIndex: LongInt;
  Match: TAbiDriverMatch;
  Names: TStringArray;
  Kind: LongWord;

  procedure AddMatch(const Fields: TAbiDriverMatch);
  begin
    SetLength(Result.Matches, Length(Result.Matches) + 1);
    Result.Matches[High(Result.Matches)] := Fields;
  end;

begin
  Result := Default(TDriverManifest);
  Tables := nil;
  Section := '';
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    for LineIndex := 0 to Lines.Count - 1 do
    begin
      Line := StripComment(Lines[LineIndex]);
      if Line = '' then
        Continue;
      if Copy(Line, 1, 2) = '[[' then
      begin
        Section := Trim(Copy(Line, 3, Length(Line) - 4));
        if Section <> 'match' then
          Fail(LineIndex + 1, 'unknown array of tables: ' + Section);
        SetLength(Tables, Length(Tables) + 1);
        Tables[High(Tables)].Fields := BlankMatch;
        Tables[High(Tables)].Ids := nil;
        Continue;
      end;
      if Line[1] = '[' then
      begin
        Section := Trim(Copy(Line, 2, Length(Line) - 2));
        Continue;
      end;
      Equals := Pos('=', Line);
      if Equals = 0 then
        Fail(LineIndex + 1, 'key = value was expected');
      Key := Trim(Copy(Line, 1, Equals - 1));
      Value := Trim(Copy(Line, Equals + 1, MaxInt));
      if Section = 'match' then
        SetMatchKey(Tables[High(Tables)], LineIndex + 1, Key, Value)
      else if Section = 'publishes' then
      begin
        if Key = 'classes' then
        begin
          Names := ParseStringArray(LineIndex + 1, Value);
          for Index := 0 to High(Names) do
          begin
            Kind := ClassKindOfName(Names[Index]);
            if Kind = 0 then
              Fail(LineIndex + 1, 'unknown class: ' + Names[Index]);
            SetLength(Result.Publishes, Length(Result.Publishes) + 1);
            Result.Publishes[High(Result.Publishes)] := Kind;
          end;
        end;
      end
      else if Section = 'service' then
      begin
        if Key = 'port' then
          Result.ServicePort := Unquote(LineIndex + 1, Value);
      end
      else if Section = '' then
      begin
        if Key = 'name' then
          Result.Name := Unquote(LineIndex + 1, Value)
        else if Key = 'version' then
          Result.Version := Unquote(LineIndex + 1, Value)
        else if Key = 'mode' then
          Result.Modes := ParseStringArray(LineIndex + 1, Value)
        else if Key = 'memory-limit' then
          Result.MemoryLimit := ParseSize(LineIndex + 1, Unquote(LineIndex + 1, Value))
        else if Key = 'test' then
          Result.IsTest := Value = 'true';
        { Other keys (license, reference, protocol, host...) are the
          service's or the installer's. }
      end;
      { Other tables ([grant], [firmware], [restart]) are not read at U1. }
    end;
  finally
    Lines.Free;
  end;
  if Result.Name = '' then
    raise EManifest.Create('the manifest has no name');
  if Length(Result.Modes) = 0 then
    raise EManifest.Create('the manifest has no mode');
  for Index := 0 to High(Result.Modes) do
    if (Result.Modes[Index] <> 'user') and (Result.Modes[Index] <> 'kernel') then
      raise EManifest.Create('unknown mode: ' + Result.Modes[Index]);
  for Index := 0 to High(Tables) do
  begin
    if Length(Tables[Index].Ids) = 0 then
      AddMatch(Tables[Index].Fields)
    else
      for IdIndex := 0 to High(Tables[Index].Ids) do
      begin
        Match := Tables[Index].Fields;
        ApplyId(0, Tables[Index].Ids[IdIndex], Match);
        AddMatch(Match);
      end;
  end;
end;

function LoadDriverManifest(const Path: string): TDriverManifest;
var
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  try
    Lines.LoadFromFile(Path);
    Result := ParseDriverManifest(Lines.Text);
  finally
    Lines.Free;
  end;
end;

function ManifestToServiceEntry(const Manifest: TDriverManifest): TAbiDriverServiceDriver;
var
  Index: LongInt;
  HasKernel: Boolean;
begin
  Result := Default(TAbiDriverServiceDriver);
  Result.Header.Size := SizeOf(Result);
  Result.Header.Kind := DriverServiceRegisterDriver;
  if Length(Manifest.Name) >= DriverNameLength then
    raise EManifest.Create('the name is too long');
  if Length(Manifest.Version) >= DriverVersionLength then
    raise EManifest.Create('the version is too long');
  if Length(Manifest.Matches) > DriverIndexMaximumMatches then
    raise EManifest.CreateFmt('more than %d matches', [DriverIndexMaximumMatches]);
  if Length(Manifest.Publishes) > DriverMaximumClassDevices then
    raise EManifest.Create('too many classes');
  Move(Manifest.Name[1], Result.Name[0], Length(Manifest.Name));
  if Manifest.Version <> '' then
    Move(Manifest.Version[1], Result.Version[0], Length(Manifest.Version));
  HasKernel := False;
  for Index := 0 to High(Manifest.Modes) do
    if Manifest.Modes[Index] = 'kernel' then
      HasKernel := True;
  if HasKernel then
    Result.Flags := Result.Flags or DriverIndexDualMode;
  if Manifest.Modes[0] = 'user' then
    Result.Flags := Result.Flags or DriverIndexUserMode;
  if Manifest.IsTest then
    Result.Flags := Result.Flags or DriverIndexTest;
  Result.MemoryLimit := Manifest.MemoryLimit;
  for Index := 0 to High(Manifest.Publishes) do
    Result.Publishes[Index] := Manifest.Publishes[Index];
  Result.MatchCount := Length(Manifest.Matches);
  for Index := 0 to High(Manifest.Matches) do
    Result.Matches[Index] := Manifest.Matches[Index];
end;

end.
