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
  What ACPI says of the audio coprocessor's microphones: below the
  ACP's PCI device, the device with _ADR 2 is its PDM microphone
  interface when its _DSD has "acp-audio-device-type" 2 (as Linux's
  pci-ps.c looks for it). The ACP's own _WOV (wake on voice), on
  machines that have it, says whether microphones are fitted; it is
  reported, not required (Linux's ACP 6.3 driver does not read it).
}
unit Drivers.AcpPdmAcpi;

{$mode objfpc}

interface

uses
  Io.Pci;

type
  TAcpAcpiFindings = record
    { The namespace is loaded and has the ACP's device. }
    HasAcpNode: Boolean;
    { A device with _ADR 2 below it, and its "acp-audio-device-type"
      (-1 if it has none). }
    HasMicrophoneDevice: Boolean;
    DeviceType: Int64;
    { _WOV found, and what it returned. }
    HasWakeOnVoice: Boolean;
    WakeOnVoice: QWord;
  end;

{ Passive level (takes the AML interpreter's lock). }
procedure ReadAcpAcpiFindings(Pci: PPciDevice; out Findings: TAcpAcpiFindings);

implementation

uses
  Firmware.AmlNamespace,
  Firmware.AmlValues,
  Firmware.AcpiDeviceWalk,
  Firmware.AcpiProperties,
  Io.AcpiNamespace,
  Io.AcpiPciDevices,
  Drivers.AcpPdmRules;

const
  NoAddress = High(QWord);

function FindMicrophoneNode(AcpNode: PAmlNode): PAmlNode;
var
  Child: PAmlNode;
begin
  Child := AcpNode^.FirstChild;
  while Child <> nil do
  begin
    if (Child^.Kind = NodeDevice) and (ChildInteger(Child, '_ADR', NoAddress) = AcpMicrophoneAddress) then
      Exit(Child);
    Child := Child^.NextSibling;
  end;
  Result := nil;
end;

procedure ReadAcpAcpiFindings(Pci: PPciDevice; out Findings: TAcpAcpiFindings);
var
  AcpNode: PAmlNode;
  Microphone: PAmlNode;
  Value: TAmlValue;
  Number: QWord;
begin
  Findings.HasAcpNode := False;
  Findings.HasMicrophoneDevice := False;
  Findings.DeviceType := -1;
  Findings.HasWakeOnVoice := False;
  Findings.WakeOnVoice := 0;
  if not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  AcpNode := FindPciDeviceNode(Pci^.Segment, Pci^.Bus, Pci^.Device, Pci^.FunctionNumber);
  if AcpNode <> nil then
  begin
    Findings.HasAcpNode := True;
    if EvaluateChild(AcpNode, '_WOV', Value) then
    begin
      Findings.HasWakeOnVoice := True;
      if Value.Kind = AmlInteger then
        Findings.WakeOnVoice := Value.Integer;
      ReleaseValue(Value);
    end;
    Microphone := FindMicrophoneNode(AcpNode);
    if Microphone <> nil then
    begin
      Findings.HasMicrophoneDevice := True;
      if EvaluateChild(Microphone, '_DSD', Value) then
      begin
        if DevicePropertyInteger(Value, 'acp-audio-device-type', Number) then
          Findings.DeviceType := Int64(Number);
        ReleaseValue(Value);
      end;
    end;
  end;
  UnlockAmlInterpreter;
end;

end.
