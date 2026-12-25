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
                             driver.test=usb (an I2C one: driver.test=i2c)
    [publishes] classes      "keyboard-light", "gamepad", "camera", "serial",
                             "service" (a user-mode class service's
                             driver), "sensor", "nvmem", "test",
                             "random", "input", "block" (1.5)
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
    [[match]] of an I2C device (1.3): bus = "i2c" and one of
      acpi-id = "INT3499"    the ACPI device's id (or a list)
      compatible = "atmel,24c02"   a PRP0001 device's compatible (or a
                             list; Linux's of_device_id)
      name = "24c02"         the I2C client's name (or a list;
                             Linux's i2c_device_id)
    [grant]                  what the device grant may do beyond its
                             bus (1.3, I2C devices):
      acpi-methods = ["RDVL"]  the device's own methods it may evaluate
                             (four characters each; never the kernel's
                             power, enumeration and sleep methods)
      dsm = ["UUID/1,2"]     the _DSM functions it may call, per UUID
                             (function 0, the query, always)
    [[match]] of a PCI function (1.5): bus = "pci" and
      id = ["pci:v1AF4d1044", "pci:v10EC"]   vendor and device, or the
                             vendor alone
      pci-class = "FF0000/FF0000"  the class code under a mask (Linux's
                             PCI_DEVICE_CLASS)
    [grant] of a PCI function (1.5):
      dma = true             DMA buffers (in a domain of its own)
      ports = true           its I/O BARs
      config-write = ["0x40-0x4F"]  configuration registers it may write
                             (its own, past the standard header)
      aspm = true, ltr = true  the link's ASPM and clock request bits,
                             the LTR enable

  An id (or text) list makes one index match per item (with the table's
  other conditions). Errors name the line.
}
unit Driver.Manifest;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  PendingDriversAbi;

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
    { Each match's text (an I2C match's id, compatible or name). }
    MatchTexts: array of TAbiDriverMatchText;
    AcpiMethods: array of string;
    AcpiFunctions: array of TAbiDriverAcpiFunctions;
    { [service] port: the class service's port ('' none). }
    ServicePort: string;
    { 1.5, a PCI driver's [grant]: DriverPciRight*, the configuration
      ranges it may write. }
    PciRights: LongWord;
    PciRanges: array of TAbiDriverPciConfigRange;
  end;

{ Raises EManifest on what it cannot read. }
function ParseDriverManifest(const Text: string): TDriverManifest;
function LoadDriverManifest(const Path: string): TDriverManifest;
{ The index entry (DriverIndexDualMode, DriverIndexUserMode as the first
  mode, DriverIndexTest). Raises EManifest if it does not fit. }
function ManifestToServiceEntry(const Manifest: TDriverManifest): TAbiDriverServiceDriver;
function ClassKindOfName(const Name: string): LongWord;
function ClassKindName(Kind: LongWord): string;
{ 1.5: whether the manifest's matches are PCI functions' (its grant
  policy then goes to the kernel before its entry), and the policy. }
function ManifestIsPci(const Manifest: TDriverManifest): Boolean;
function ManifestToPciPolicy(const Manifest: TDriverManifest): TAbiDriverServicePciPolicy;

implementation

uses
  Driver.I2cBus;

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
  else if Name = 'sensor' then
    Result := DriverClassSensor
  else if Name = 'nvmem' then
    Result := DriverClassNvmem
  else if Name = 'serial' then
    Result := DriverClassSerial
  else if Name = 'service' then
    Result := DriverClassService
  else if Name = 'random' then
    Result := DriverClassRandom
  else if Name = 'input' then
    Result := DriverClassInput
  else if Name = 'block' then
    Result := DriverClassBlock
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
    DriverClassSensor: Result := 'sensor';
    DriverClassNvmem: Result := 'nvmem';
    DriverClassSerial: Result := 'serial';
    DriverClassService: Result := 'service';
    DriverClassRandom: Result := 'random';
    DriverClassInput: Result := 'input';
    DriverClassBlock: Result := 'block';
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
  Start: LongInt;
  InString: Boolean;
begin
  Result := nil;
  if (Length(Value) < 2) or (Value[1] <> '[') or (Value[Length(Value)] <> ']') then
    Fail(Line, 'an array was expected: ' + Value);
  Inner := Trim(Copy(Value, 2, Length(Value) - 2));
  if Inner = '' then
    Exit;
  { Split at commas outside strings ("atmel,24c02" is one). }
  Parts := nil;
  Start := 1;
  InString := False;
  for Index := 1 to Length(Inner) do
    if Inner[Index] = '"' then
      InString := not InString
    else if (Inner[Index] = ',') and not InString then
    begin
      SetLength(Parts, Length(Parts) + 1);
      Parts[High(Parts)] := Copy(Inner, Start, Index - Start);
      Start := Index + 1;
    end;
  SetLength(Parts, Length(Parts) + 1);
  Parts[High(Parts)] := Copy(Inner, Start, Length(Inner) - Start + 1);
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
    { An I2C match's texts and their kind. }
    Texts: TStringArray;
    TextKind: LongWord;
  end;

{ usb:vXXXX or usb:vXXXXpYYYY (pci:vXXXX or pci:vXXXXdYYYY for a PCI
  match) into Match. }
procedure ApplyId(Line: LongInt; const Id: string; var Match: TAbiDriverMatch);
var
  Rest: string;
  ProductAt: LongInt;
begin
  if Match.Bus = DeviceBusPci then
  begin
    if Copy(Id, 1, 5) <> 'pci:v' then
      Fail(Line, 'a PCI id (pci:vXXXXdYYYY) was expected: ' + Id);
    Rest := Copy(Id, 6, MaxInt);
    ProductAt := Pos('d', LowerCase(Rest));
    if ProductAt = 0 then
      Match.Vendor := ParseHex(Line, Rest)
    else
    begin
      Match.Vendor := ParseHex(Line, Copy(Rest, 1, ProductAt - 1));
      Match.Product := ParseHex(Line, Copy(Rest, ProductAt + 1, MaxInt));
    end;
    if (Match.Vendor > $FFFF) or ((Match.Product <> DriverMatchAny) and (Match.Product > $FFFF)) then
      Fail(Line, 'a PCI id has 16-bit vendor and device: ' + Id);
    Exit;
  end;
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
    if Unquote(Line, Value) = 'i2c' then
      Table.Fields.Bus := DeviceBusI2c
    else if Unquote(Line, Value) = 'pci' then
      Table.Fields.Bus := DeviceBusPci
    else if Unquote(Line, Value) <> 'usb' then
      Fail(Line, 'only USB, I2C and PCI matches are known');
  end
  else if Key = 'pci-class' then
  begin
    Range := Unquote(Line, Value).Split(['/']);
    if Length(Range) <> 2 then
      Fail(Line, 'a class code and mask (CCSSPP/MMMMMM) was expected: ' + Value);
    Table.Fields.DeviceClass := ParseHex(Line, Range[0]);
    Table.Fields.DeviceSubclass := ParseHex(Line, Range[1]);
    if (Table.Fields.DeviceClass > $FFFFFF) or (Table.Fields.DeviceSubclass > $FFFFFF) then
      Fail(Line, 'a 24-bit class code and mask were expected: ' + Value);
  end
  else if (Key = 'acpi-id') or (Key = 'compatible') or (Key = 'name') then
  begin
    if Table.TextKind <> DriverMatchTextNone then
      Fail(Line, 'one of acpi-id, compatible and name a match');
    if Key = 'acpi-id' then
      Table.TextKind := DriverMatchTextAcpiId
    else if Key = 'compatible' then
      Table.TextKind := DriverMatchTextCompatible
    else
      Table.TextKind := DriverMatchTextI2cName;
    if (Value <> '') and (Value[1] = '[') then
      Table.Texts := ParseStringArray(Line, Value)
    else
    begin
      SetLength(Table.Texts, 1);
      Table.Texts[0] := Unquote(Line, Value);
    end;
    for Number := 0 to High(Table.Texts) do
      if (Table.Texts[Number] = '') or (Length(Table.Texts[Number]) >= DriverMatchTextLength) then
        Fail(Line, 'a match text of 1 to 47 characters was expected: ' + Table.Texts[Number]);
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

{ [grant] acpi-methods and dsm. }
procedure SetGrantKey(var Manifest: TDriverManifest; Line: LongInt; const Key, Value: string);
var
  Items: TStringArray;
  Index: LongInt;
  Slash: LongInt;
  Entry: TAbiDriverAcpiFunctions;
  Numbers: TStringArray;
  Part: LongInt;
  Number: LongInt;
  Character: Char;
  Range: TAbiDriverPciConfigRange;
begin
  if Key = 'acpi-methods' then
  begin
    Items := ParseStringArray(Line, Value);
    for Index := 0 to High(Items) do
    begin
      if Length(Items[Index]) <> 4 then
        Fail(Line, 'an ACPI method name has four characters: ' + Items[Index]);
      for Character in Items[Index] do
        if not (Character in ['A'..'Z', '0'..'9', '_']) then
          Fail(Line, 'not an ACPI method name: ' + Items[Index]);
      if Items[Index] = '_DSM' then
        Fail(Line, '_DSM is granted by function (dsm = ...)');
      SetLength(Manifest.AcpiMethods, Length(Manifest.AcpiMethods) + 1);
      Manifest.AcpiMethods[High(Manifest.AcpiMethods)] := Items[Index];
    end;
  end
  else if Key = 'dsm' then
  begin
    Items := ParseStringArray(Line, Value);
    for Index := 0 to High(Items) do
    begin
      Entry := Default(TAbiDriverAcpiFunctions);
      Slash := Pos('/', Items[Index]);
      if Slash = 0 then
        Fail(Line, 'UUID/functions was expected: ' + Items[Index]);
      if not ParseAcpiUuid(Copy(Items[Index], 1, Slash - 1), TAcpiUuid(Entry.Uuid)) then
        Fail(Line, 'a UUID was expected: ' + Copy(Items[Index], 1, Slash - 1));
      Numbers := Copy(Items[Index], Slash + 1, MaxInt).Split([',']);
      for Part := 0 to High(Numbers) do
      begin
        if not TryStrToInt(Trim(Numbers[Part]), Number) or (Number < 0) or (Number > 63) then
          Fail(Line, 'a _DSM function (0-63) was expected: ' + Numbers[Part]);
        Entry.Functions := Entry.Functions or (QWord(1) shl Number);
      end;
      SetLength(Manifest.AcpiFunctions, Length(Manifest.AcpiFunctions) + 1);
      Manifest.AcpiFunctions[High(Manifest.AcpiFunctions)] := Entry;
    end;
  end
  else if (Key = 'dma') or (Key = 'ports') or (Key = 'aspm') or (Key = 'ltr') then
  begin
    if (Value <> 'true') and (Value <> 'false') then
      Fail(Line, 'true or false was expected: ' + Value);
    if Value = 'true' then
    begin
      if Key = 'dma' then
        Manifest.PciRights := Manifest.PciRights or DriverPciRightDma
      else if Key = 'ports' then
        Manifest.PciRights := Manifest.PciRights or DriverPciRightPorts
      else if Key = 'aspm' then
        Manifest.PciRights := Manifest.PciRights or DriverPciRightAspm
      else
        Manifest.PciRights := Manifest.PciRights or DriverPciRightLtr;
    end;
  end
  else if Key = 'config-write' then
  begin
    Items := ParseStringArray(Line, Value);
    for Index := 0 to High(Items) do
    begin
      Numbers := Items[Index].Split(['-']);
      if Length(Numbers) = 1 then
      begin
        SetLength(Numbers, 2);
        Numbers[1] := Numbers[0];
      end;
      if Length(Numbers) <> 2 then
        Fail(Line, 'a range (0xFIRST-0xLAST) was expected: ' + Items[Index]);
      if Length(Manifest.PciRanges) >= DriverPciMaximumConfigRanges then
        Fail(Line, Format('more than %d configuration ranges', [DriverPciMaximumConfigRanges]));
      Range.First := ParseHex(Line, StringReplace(Trim(Numbers[0]), '0x', '', [rfIgnoreCase]));
      Range.Last := ParseHex(Line, StringReplace(Trim(Numbers[1]), '0x', '', [rfIgnoreCase]));
      if (Range.First < $40) or (Range.Last > $FFF) or (Range.First > Range.Last) then
        Fail(Line, 'a configuration range within 0x40-0xFFF was expected: ' + Items[Index]);
      SetLength(Manifest.PciRanges, Length(Manifest.PciRanges) + 1);
      Manifest.PciRanges[High(Manifest.PciRanges)] := Range;
    end;
  end
  else if Key <> 'kind' then
    Fail(Line, 'unknown grant key: ' + Key);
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

  procedure AddMatch(const Fields: TAbiDriverMatch; Kind: LongWord; const MatchText: string);
  var
    Text: TAbiDriverMatchText;
  begin
    SetLength(Result.Matches, Length(Result.Matches) + 1);
    Result.Matches[High(Result.Matches)] := Fields;
    Text := Default(TAbiDriverMatchText);
    Text.Kind := Kind;
    if MatchText <> '' then
      Move(MatchText[1], Text.Text[0], Length(MatchText));
    SetLength(Result.MatchTexts, Length(Result.MatchTexts) + 1);
    Result.MatchTexts[High(Result.MatchTexts)] := Text;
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
        Tables[High(Tables)].Texts := nil;
        Tables[High(Tables)].TextKind := DriverMatchTextNone;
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
      else if Section = 'grant' then
        SetGrantKey(Result, LineIndex + 1, Key, Value)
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
      { Other tables ([firmware], [restart]) are not read yet. }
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
    if (Tables[Index].Fields.Bus = DeviceBusPci) and (Length(Tables[Index].Texts) <> 0) then
      raise EManifest.Create('acpi-id, compatible and name are I2C match keys')
    else if Tables[Index].Fields.Bus = DeviceBusI2c then
    begin
      if (Length(Tables[Index].Texts) = 0) or (Length(Tables[Index].Ids) <> 0) then
        raise EManifest.Create('an I2C match needs an acpi-id, compatible or name (and no USB id)');
      for IdIndex := 0 to High(Tables[Index].Texts) do
        AddMatch(Tables[Index].Fields, Tables[Index].TextKind, Tables[Index].Texts[IdIndex]);
    end
    else if Length(Tables[Index].Texts) <> 0 then
      raise EManifest.Create('acpi-id, compatible and name are I2C match keys')
    else if Length(Tables[Index].Ids) = 0 then
      AddMatch(Tables[Index].Fields, DriverMatchTextNone, '')
    else
      for IdIndex := 0 to High(Tables[Index].Ids) do
      begin
        Match := Tables[Index].Fields;
        ApplyId(0, Tables[Index].Ids[IdIndex], Match);
        AddMatch(Match, DriverMatchTextNone, '');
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
  begin
    Result.Matches[Index] := Manifest.Matches[Index];
    if Index <= High(Manifest.MatchTexts) then
      Result.MatchTexts[Index] := Manifest.MatchTexts[Index];
  end;
  if Length(Manifest.AcpiMethods) > DriverIndexMaximumAcpiMethods then
    raise EManifest.CreateFmt('more than %d ACPI methods', [DriverIndexMaximumAcpiMethods]);
  for Index := 0 to High(Manifest.AcpiMethods) do
    Move(Manifest.AcpiMethods[Index][1], Result.AcpiMethods[Index * 4], 4);
  if Length(Manifest.AcpiFunctions) > DriverIndexMaximumAcpiFunctions then
    raise EManifest.CreateFmt('more than %d _DSM UUIDs', [DriverIndexMaximumAcpiFunctions]);
  for Index := 0 to High(Manifest.AcpiFunctions) do
    Result.AcpiFunctions[Index] := Manifest.AcpiFunctions[Index];
end;

function ManifestIsPci(const Manifest: TDriverManifest): Boolean;
begin
  Result := (Length(Manifest.Matches) > 0) and (Manifest.Matches[0].Bus = DeviceBusPci);
end;

function ManifestToPciPolicy(const Manifest: TDriverManifest): TAbiDriverServicePciPolicy;
var
  Index: LongInt;
begin
  Result := Default(TAbiDriverServicePciPolicy);
  Result.Header.Size := SizeOf(Result);
  Result.Header.Kind := DriverServiceRegisterPciPolicy;
  if Length(Manifest.Name) >= DriverNameLength then
    raise EManifest.Create('the name is too long');
  Move(Manifest.Name[1], Result.Name[0], Length(Manifest.Name));
  Result.Rights := Manifest.PciRights;
  Result.RangeCount := Length(Manifest.PciRanges);
  for Index := 0 to High(Manifest.PciRanges) do
    Result.Ranges[Index] := Manifest.PciRanges[Index];
end;

end.
