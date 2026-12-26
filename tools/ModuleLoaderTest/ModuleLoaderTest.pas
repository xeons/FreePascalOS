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
  ModuleLoaderTest: the module loader's plain units on the host
  (docs/architecture/module-loader.md, "Tests").

    ModuleLoaderTest link OBJECT amd64|arm64 BASE SYMBOLS OUTPUT
      Lays OBJECT out at BASE (hexadecimal), resolves its undefined
      symbols from SYMBOLS (lines "NAME ADDRESS"), applies its
      relocations and writes OUTPUT.bin (the block) and OUTPUT.txt
      (where everything went). The status of the file and of each step
      goes to standard output, a refusal as "refused: ...".
      run-module-loader-test.py compares the block with GNU ld's link
      of the same object and decodes every relocated field.

    ModuleLoaderTest open FILE amd64|arm64
      Only checks FILE (the malformed files of the test).

    ModuleLoaderTest index FILE
      Reads FILE as a module index or manifest (Modules.Manifest) and
      prints what it read; every rule is written again by
      FormatMatchRule and must come out as it went in.

    ModuleLoaderTest rules
      Match rules of every form, made by the drivers' own builders:
      each is written, read back (Io.MatchRuleText) and compared field
      by field.
}
program ModuleLoaderTest;

{$mode objfpc}
{$pointermath on}

uses
  Abi.SystemCalls,
  Elf64,
  Io.DeviceMatching,
  Io.UsbMatching,
  Io.AcpiMatching,
  Io.SubFunctionMatching,
  Io.DeviceTreeMatching,
  Io.MatchRuleText,
  Modules.Manifest,
  Modules.ElfImage,
  Modules.Layout,
  Modules.Relocation;

type
  TNamedAddress = record
    Name: AnsiString;
    Address: QWord;
  end;

var
  NamedAddresses: array of TNamedAddress;

function ReadWholeFile(const Path: AnsiString; out Contents: PByte; out Size: QWord): Boolean;
var
  Input: File;
begin
  Result := False;
  Contents := nil;
  Size := 0;
  Assign(Input, Path);
  {$I-}
  Reset(Input, 1);
  {$I+}
  if IOResult <> 0 then
    Exit;
  Size := FileSize(Input);
  Contents := GetMem(Size + 1);
  if Size > 0 then
    BlockRead(Input, Contents^, Size);
  Close(Input);
  Result := True;
end;

procedure WriteWholeFile(const Path: AnsiString; Contents: PByte; Size: QWord);
var
  Output: File;
begin
  Assign(Output, Path);
  Rewrite(Output, 1);
  if Size > 0 then
    BlockWrite(Output, Contents^, Size);
  Close(Output);
end;

function ParseHex(const Text: AnsiString; out Value: QWord): Boolean;
var
  Index: LongInt;
  Digit: LongInt;
  Start: LongInt;
begin
  Value := 0;
  Start := 1;
  if (Length(Text) > 2) and (Text[1] = '0') and ((Text[2] = 'x') or (Text[2] = 'X')) then
    Start := 3;
  if Start > Length(Text) then
    Exit(False);
  for Index := Start to Length(Text) do
  begin
    case Text[Index] of
      '0'..'9': Digit := Ord(Text[Index]) - Ord('0');
      'a'..'f': Digit := Ord(Text[Index]) - Ord('a') + 10;
      'A'..'F': Digit := Ord(Text[Index]) - Ord('A') + 10;
    else
      Exit(False);
    end;
    Value := (Value shl 4) or QWord(Digit);
  end;
  Result := True;
end;

function HexText(Value: QWord): AnsiString;
const
  Digits: array[0..15] of Char = '0123456789abcdef';
var
  Index: LongInt;
begin
  SetLength(Result, 16);
  for Index := 16 downto 1 do
  begin
    Result[Index] := Digits[Value and 15];
    Value := Value shr 4;
  end;
end;

procedure ReadNamedAddresses(const Path: AnsiString);
var
  Input: Text;
  Line: AnsiString;
  Space: LongInt;
  Address: QWord;
begin
  SetLength(NamedAddresses, 0);
  Assign(Input, Path);
  Reset(Input);
  while not Eof(Input) do
  begin
    ReadLn(Input, Line);
    Space := Pos(' ', Line);
    if Space <= 1 then
      Continue;
    if not ParseHex(Copy(Line, Space + 1, Length(Line)), Address) then
      Continue;
    SetLength(NamedAddresses, Length(NamedAddresses) + 1);
    NamedAddresses[High(NamedAddresses)].Name := Copy(Line, 1, Space - 1);
    NamedAddresses[High(NamedAddresses)].Address := Address;
  end;
  Close(Input);
end;

function ResolveFromFile(Name: PChar; Context: Pointer; out Address: QWord): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(NamedAddresses) do
    if NamedAddresses[Index].Name = AnsiString(Name) then
    begin
      Address := NamedAddresses[Index].Address;
      Exit(True);
    end;
  Address := 0;
  Result := False;
end;

function MachineOf(const Text: AnsiString; out Machine: Word): Boolean;
begin
  Result := True;
  if Text = 'amd64' then
    Machine := ElfMachineAmd64
  else if Text = 'arm64' then
    Machine := ElfMachineAarch64
  else
    Result := False;
end;

function OpenFile(const Path: AnsiString; Machine: Word; out Image: TModuleImage): Boolean;
var
  Contents: PByte;
  Size: QWord;
  Status: TModuleImageStatus;
begin
  Result := False;
  if not ReadWholeFile(Path, Contents, Size) then
  begin
    WriteLn('refused: cannot read ', Path);
    Exit;
  end;
  Status := OpenModuleImage(Contents, Size, Machine, Image);
  if Status <> ModuleImageValid then
  begin
    WriteLn('refused: ', ModuleImageStatusText(Status));
    Exit;
  end;
  WriteLn('valid: ', Image.SectionCount, ' sections, ', Image.SymbolCount, ' symbols');
  Result := True;
end;

function RunLink(const ObjectPath, MachineText, BaseText, SymbolsPath, OutputPath: AnsiString): LongInt;
var
  Machine: Word;
  Base: QWord;
  Image: TModuleImage;
  SectionOffsets: PQWord;
  SymbolValues: PQWord;
  Slots: TModuleSlots;
  Layout: TModuleLayout;
  Buffer: PByte;
  Index: LongInt;
  Section: PElfSectionHeader;
  FailedSymbol: LongWord;
  Resolution: TSymbolResolution;
  Failure: TRelocationFailure;
  Report: Text;
  Region: TModuleRegion;
begin
  Result := 1;
  if not MachineOf(MachineText, Machine) or not ParseHex(BaseText, Base) then
  begin
    WriteLn('usage: bad machine or base');
    Exit;
  end;
  if not OpenFile(ObjectPath, Machine, Image) then
    Exit(2);
  ReadNamedAddresses(SymbolsPath);
  SectionOffsets := GetMem(Image.SectionCount * SizeOf(QWord));
  SymbolValues := GetMem(Image.SymbolCount * SizeOf(QWord));
  Slots.AddressSlots := GetMem(Image.SymbolCount * SizeOf(LongInt));
  Slots.VeneerSlots := GetMem(Image.SymbolCount * SizeOf(LongInt));
  CountArchitectureSlots(Image, Slots);
  if not LayOutModule(Image, SectionOffsets, Slots.VeneerSlotCount, Slots.AddressSlotCount, Layout) then
  begin
    WriteLn('refused: the sections cannot be laid out');
    Exit(2);
  end;
  Resolution := ResolveModuleSymbols(Image, SectionOffsets, Base, @ResolveFromFile, nil, SymbolValues, FailedSymbol);
  if Resolution <> SymbolsResolved then
  begin
    case Resolution of
      SymbolUnknown: WriteLn('refused: unknown symbol ', ModuleSymbolName(Image, FailedSymbol));
      SymbolCommon: WriteLn('refused: common symbol ', ModuleSymbolName(Image, FailedSymbol));
    else
      WriteLn('refused: symbol in a bad section ', ModuleSymbolName(Image, FailedSymbol));
    end;
    Exit(2);
  end;
  Buffer := GetMem(Layout.TotalSize + 1);
  FillChar(Buffer^, Layout.TotalSize + 1, 0);
  for Index := 1 to LongInt(Image.SectionCount) - 1 do
  begin
    Section := ModuleSection(Image, LongWord(Index));
    if (SectionOffsets[Index] <> ModuleSectionNotPlaced) and (Section^.SectionType <> ElfSectionNoBits) then
      Move(ModuleSectionContents(Image, LongWord(Index))^, Buffer[SectionOffsets[Index]], Section^.Size);
  end;
  if not ApplyModuleRelocations(Image, Layout, SectionOffsets, SymbolValues, Slots, Buffer, Base, Failure) then
  begin
    WriteLn('refused: relocation ', Failure.Index, ' of ', ModuleSectionName(Image, Failure.Section), ' (type ',
      Failure.RelocationType, ', symbol ', ModuleSymbolName(Image, Failure.Symbol), '): ', Failure.Reason);
    Exit(2);
  end;
  WriteWholeFile(OutputPath + '.bin', Buffer, Layout.TotalSize);
  Assign(Report, OutputPath + '.txt');
  Rewrite(Report);
  WriteLn(Report, 'base ', HexText(Base));
  WriteLn(Report, 'size ', HexText(Layout.TotalSize));
  for Region := Low(TModuleRegion) to High(TModuleRegion) do
    WriteLn(Report, 'region ', Ord(Region), ' ', HexText(Base + Layout.RegionOffset[Region]), ' ',
      HexText(Layout.RegionSize[Region]));
  for Index := 1 to LongInt(Image.SectionCount) - 1 do
    if SectionOffsets[Index] <> ModuleSectionNotPlaced then
      WriteLn(Report, 'section ', Index, ' ', ModuleSectionName(Image, LongWord(Index)), ' ',
        HexText(Base + SectionOffsets[Index]), ' ', Ord(SectionRegion(ModuleSection(Image, LongWord(Index))^)));
  for Index := 1 to LongInt(Image.SymbolCount) - 1 do
  begin
    WriteLn(Report, 'symbol ', Index, ' ', HexText(SymbolValues[Index]), ' ', ModuleSymbolName(Image, LongWord(Index)));
    if Slots.VeneerSlots[Index] <> NoSlot then
      WriteLn(Report, 'veneer ', Index, ' ', HexText(Base + Layout.VeneerOffset +
        QWord(Slots.VeneerSlots[Index]) * ModuleVeneerSize));
    if Slots.AddressSlots[Index] <> NoSlot then
      WriteLn(Report, 'slot ', Index, ' ', HexText(Base + Layout.AddressTableOffset +
        QWord(Slots.AddressSlots[Index]) * ModuleAddressSlotSize));
  end;
  Close(Report);
  WriteLn('linked: ', HexText(Layout.TotalSize), ' bytes');
  Result := 0;
end;

function RunOpen(const Path, MachineText: AnsiString): LongInt;
var
  Machine: Word;
  Image: TModuleImage;
begin
  if not MachineOf(MachineText, Machine) then
    Exit(1);
  if OpenFile(Path, Machine, Image) then
    Result := 0
  else
    Result := 2;
end;

function RulesEqual(constref First, Second: TDeviceMatch): Boolean;
begin
  Result := (First.Bus = Second.Bus) and (First.VendorId = Second.VendorId) and (First.DeviceId = Second.DeviceId) and
    (First.DeviceIdLast = Second.DeviceIdLast) and (First.SubsystemVendorId = Second.SubsystemVendorId) and
    (First.SubsystemId = Second.SubsystemId) and (First.ClassCode = Second.ClassCode) and
    (First.ClassMask = Second.ClassMask) and (First.BcdDeviceLow = Second.BcdDeviceLow) and
    (First.BcdDeviceHigh = Second.BcdDeviceHigh) and (First.DeviceClass = Second.DeviceClass) and
    (First.DeviceSubclass = Second.DeviceSubclass) and (First.DeviceProtocol = Second.DeviceProtocol) and
    (First.InterfaceClass = Second.InterfaceClass) and (First.InterfaceSubclass = Second.InterfaceSubclass) and
    (First.InterfaceProtocol = Second.InterfaceProtocol) and (First.InterfaceNumber = Second.InterfaceNumber) and
    (First.TextKind = Second.TextKind) and
    ((First.Text = nil) = (Second.Text = nil)) and ((First.Text = nil) or (AnsiString(First.Text) = AnsiString(Second.Text))) and
    ((First.Compatible = nil) = (Second.Compatible = nil)) and
    ((First.Compatible = nil) or (AnsiString(First.Compatible) = AnsiString(Second.Compatible)));
end;

function RunRules: LongInt;
var
  Samples: array of TDeviceMatch;
  Index: LongInt;
  Text: TMatchText;
  Again: TMatchText;
  Copy: array[0..MatchTextLength - 1] of Char;
  Parsed: TDeviceMatch;
  Failed: LongInt;
  Identity: TSubFunctionIdentity;
  Identifiers: array[0..3] of TMatchText;

  procedure Add(constref Match: TDeviceMatch);
  begin
    SetLength(Samples, Length(Samples) + 1);
    Samples[High(Samples)] := Match;
  end;

var
  Match: TDeviceMatch;
begin
  Add(PciDeviceMatch($8086, $4DF0, nil));
  Add(PciDeviceRangeMatch($8086, $A0E8, $A0EB, nil));
  Add(PciClassMatch(MatchAny, $0C0330, $FFFFFF, nil));
  Add(PciClassMatch($1002, $030000, $FF0000, nil));
  Add(PciClassMatch(MatchAny, $040300, $FFFF00, nil));
  Match := PciDeviceMatch($10EC, $8168, nil);
  Match.SubsystemVendorId := $1043;
  Match.SubsystemId := $208F;
  Add(Match);
  Match := PciDeviceMatch($8086, $2723, nil);
  Match.SubsystemId := $0084;
  Add(Match);
  Add(UsbDeviceMatch($046D, $0825, nil));
  Add(UsbInterfaceClassMatch($0E, $01, MatchAny, nil));
  Add(UsbInterfaceClassMatch($03, MatchAny, MatchAny, nil));
  Add(UsbInterfaceClassMatch($E0, $01, $01, nil));
  Add(UsbDeviceClassMatch($09, MatchAny, MatchAny, nil));
  Add(UsbDeviceVersionMatch($0BDA, $D8D0, $0100, $0200, nil));
  Add(UsbDeviceVersionMatch($0BDA, $D8D0, $0C00, $0C00, nil));
  Match := UsbDeviceMatch($1234, $5678, nil);
  Match.BcdDeviceHigh := $0300;
  Add(Match);
  Match := UsbDeviceMatch($1234, $5678, nil);
  Match.BcdDeviceLow := $0DC0;
  Add(Match);
  Add(UsbDeviceInterfaceMatch($045E, $028E, $FF, $5D, $01, nil));
  Add(UsbDeviceInterfaceNumberMatch($2C7C, $0125, 4, nil));
  Add(UsbVendorInterfaceMatch($0BDA, $FF, MatchAny, MatchAny, nil));
  Add(AcpiIdMatch(DeviceBusAcpi, 'PNP0C50', nil));
  Add(AcpiIdMatch(DeviceBusI2c, 'ELAN0000', nil));
  Add(AcpiClassMatch(DeviceBusAcpi, $0C0330, $FFFFFF, nil));
  Add(AcpiClassMatch(DeviceBusAcpi, $010600, $FFFF00, nil));
  Add(AcpiClassMatch(DeviceBusAcpi, $010000, $FF0000, nil));
  Add(AcpiCompatibleMatch(DeviceBusAcpi, 'bosch,bma250', nil));
  Add(I2cNameMatch('elan_i2c', nil));
  Add(DeviceTreeCompatibleMatch('brcm,bcm2712-pcie', nil));
  Add(HdAudioCodecMatch($10EC, $0256, MatchAny, nil));
  Add(HdAudioCodecMatch($10EC, $0256, $00100002, nil));
  Add(HdAudioVendorMatch($8086, nil));
  Match := HdAudioCodecMatch($10EC, $0256, MatchAny, nil);
  Match.SubsystemVendorId := $1043;
  Add(Match);
  Match := HdAudioCodecMatch($8086, $2800, MatchAny, nil);
  Match.DeviceIdLast := $28FF;
  Add(Match);
  Add(SubFunctionNameMatch(DeviceBusSubFunction, 'cros-ec-fan', 0, nil));
  Add(SubFunctionNameMatch(DeviceBusComposite, 'hdmi-audio', 0, nil));
  Add(WmiGuidMatch('ABBC0F6D-8EA1-11D1-00A0-C90629100000', nil));
  Add(SdioFunctionMatch($02D0, $A9BF, nil));
  Add(SdioFunctionMatch($04B4, MatchAny, nil));

  Failed := 0;
  for Index := 0 to High(Samples) do
  begin
    FormatMatchRule(Samples[Index], Text);
    Move(Text, Copy, SizeOf(Copy));
    if not ParseMatchRule(Samples[Index].Bus, @Copy[0], Parsed) then
    begin
      WriteLn('FAILED: ', BusNameText(Samples[Index].Bus), ' ', PChar(@Text[0]), ' is not read back');
      Inc(Failed);
      Continue;
    end;
    FormatMatchRule(Parsed, Again);
    if AnsiString(PChar(@Again[0])) <> AnsiString(PChar(@Text[0])) then
    begin
      WriteLn('FAILED: ', PChar(@Text[0]), ' read back is written ', PChar(@Again[0]));
      Inc(Failed);
    end
    else if not RulesEqual(Samples[Index], Parsed) then
    begin
      WriteLn('FAILED: ', PChar(@Text[0]), ' read back has other fields');
      Inc(Failed);
    end
    else
      WriteLn('rule ', BusNameText(Samples[Index].Bus), ' ', PChar(@Text[0]));
  end;
  for Index := 0 to 5 do
  begin
    case Index of
      0: Copy := 'pci:v80';
      1: Copy := 'usb:vXYZWp0000';
      2: Copy := 'pci:c0C03301';
      3: Copy := 'usb:v1234p5678zz';
      4: Copy := 'acpi:';
    else
      Copy := 'nothing:at all';
    end;
    if ParseMatchRule(DeviceBusPci, @Copy[0], Parsed) or ParseMatchRule(DeviceBusUsb, @Copy[0], Parsed) then
    begin
      WriteLn('FAILED: ', PChar(@Copy[0]), ' is read as a rule');
      Inc(Failed);
    end;
  end;
  { An SDIO function's node (Drivers.Mmc.SdioBus): its identifiers are
    Linux's modalias and the rule's form, and the rule applies to it only. }
  FillChar(Identity, SizeOf(Identity), 0);
  Move(PChar(SdioFunctionName)^, Identity.Name[0], Length(SdioFunctionName));
  Identity.HasCodecIdentity := True;
  Identity.VendorId := $02D0;
  Identity.DeviceId := $A9BF;
  Identity.FunctionType := 7;
  FillChar(Identifiers, SizeOf(Identifiers), 0);
  if (FormatSubFunctionIdentifiers(DeviceBusSubFunction, Identity, @Identifiers[0][0], 4) <> 3) or
     (AnsiString(PChar(@Identifiers[0][0])) <> 'sdio:c07v02D0dA9BF') or
     (AnsiString(PChar(@Identifiers[1][0])) <> 'sdio:v02D0dA9BF') or
     (AnsiString(PChar(@Identifiers[2][0])) <> 'sub:mmc.sdio') then
  begin
    WriteLn('FAILED: an SDIO function''s identifiers: ', PChar(@Identifiers[0][0]), ' ', PChar(@Identifiers[1][0]));
    Inc(Failed);
  end;
  Copy := 'sdio:v02D0dA9BF';
  if not ParseMatchRule(DeviceBusSubFunction, @Copy[0], Parsed) or not SubFunctionMatchApplies(Parsed, Identity) then
  begin
    WriteLn('FAILED: sdio:v02D0dA9BF does not apply to its function');
    Inc(Failed);
  end;
  Identity.DeviceId := $A9A6;
  if SubFunctionMatchApplies(Parsed, Identity) then
  begin
    WriteLn('FAILED: sdio:v02D0dA9BF applies to 02D0:A9A6');
    Inc(Failed);
  end;
  Copy := 'sdio:';
  if ParseMatchRule(DeviceBusSubFunction, @Copy[0], Parsed) then
  begin
    WriteLn('FAILED: sdio: alone is read as a rule');
    Inc(Failed);
  end;
  WriteLn('rules: ', Length(Samples), ' read back, ', Failed, ' failed');
  if Failed = 0 then
    Result := 0
  else
    Result := 2;
end;

function RunIndex(const Path: AnsiString): LongInt;
var
  Contents: PByte;
  Size: QWord;
  List: TModuleList;
  ModuleCount: LongInt;
  RuleCount: LongInt;
  Status: TModuleListStatus;
  Index: LongInt;
  Inner: LongInt;
  Entry: PModuleListEntry;
  Rule: PModuleRule;
  Text: TMatchText;
  Failed: LongInt;
begin
  if not ReadWholeFile(Path, Contents, Size) then
    Exit(1);
  Contents[Size] := 0;
  CountModuleList(PChar(Contents), ModuleCount, RuleCount);
  FillChar(List, SizeOf(List), 0);
  List.ModuleCapacity := ModuleCount;
  List.RuleCapacity := RuleCount;
  List.Modules := GetMem((ModuleCount + 1) * SizeOf(TModuleListEntry));
  List.Rules := GetMem((RuleCount + 1) * SizeOf(TModuleRule));
  Status := ParseModuleList(PChar(Contents), List);
  if Status <> ModuleListValid then
  begin
    WriteLn('refused: line ', List.FailedLine, ': ', ModuleListStatusText(Status));
    Exit(2);
  end;
  Failed := 0;
  if List.HasInterface then
    WriteLn('interface ', HexText(List.InterfaceVersion));
  for Index := 0 to List.ModuleCount - 1 do
  begin
    Entry := @List.Modules[Index];
    Write('module ', Entry^.Name, ' class ', ModuleLoadClassText(Entry^.LoadClass));
    if Entry^.FileName <> nil then
      Write(' file ', Entry^.FileName);
    for Inner := 0 to Entry^.DependencyCount - 1 do
      Write(' depends ', Entry^.Depends[Inner]);
    for Inner := 0 to Entry^.FirmwareCount - 1 do
      Write(' firmware ', Entry^.Firmware[Inner]);
    WriteLn(' rules ', Entry^.RuleCount);
    for Inner := Entry^.FirstRule to Entry^.FirstRule + Entry^.RuleCount - 1 do
    begin
      Rule := @List.Rules[Inner];
      FormatMatchRule(Rule^.Match, Text);
      if AnsiString(PChar(@Text[0])) <> AnsiString(Rule^.Text) then
      begin
        WriteLn('FAILED: rule ', Rule^.Text, ' is written again ', PChar(@Text[0]));
        Inc(Failed);
      end;
      Write('  rule ', BusNameText(Rule^.Match.Bus), ' ', Rule^.Text);
      if Rule^.UsbDevice then
        Write(' device');
      WriteLn;
    end;
  end;
  if Failed = 0 then
    Result := 0
  else
    Result := 2;
end;

begin
  if (ParamCount = 1) and (ParamStr(1) = 'rules') then
    Halt(RunRules);
  if (ParamCount = 2) and (ParamStr(1) = 'index') then
    Halt(RunIndex(ParamStr(2)));
  if (ParamCount = 6) and (ParamStr(1) = 'link') then
    Halt(RunLink(ParamStr(2), ParamStr(3), ParamStr(4), ParamStr(5), ParamStr(6)));
  if (ParamCount = 3) and (ParamStr(1) = 'open') then
    Halt(RunOpen(ParamStr(2), ParamStr(3)));
  WriteLn('usage: ModuleLoaderTest link OBJECT amd64|arm64 BASE SYMBOLS OUTPUT');
  WriteLn('       ModuleLoaderTest open FILE amd64|arm64');
  WriteLn('       ModuleLoaderTest index FILE');
  WriteLn('       ModuleLoaderTest rules');
  Halt(1);
end.
