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
  Names for the numbers in the report: PCI vendors and classes, and the
  graphics chips the native drivers are being written for, with the
  firmware files (linux-firmware's names, in /lib/firmware) each needs.

  Only a short list: the report keeps every number, so a name missing
  here costs nothing but a lookup; the chip families are a guess from
  the device ID ranges, said as such.
}
unit HardwareReport.Names;

{$mode objfpc}{$H+}

interface

type
  TGraphicsChip = record
    Known: Boolean;
    { "AMD Navi 22 (RDNA 2, GC 10.3.1)" }
    Family: string;
    { The driver that will drive it: "amdgpu" or "intel". }
    Driver: string;
    { The /lib/firmware files it needs, as shell patterns. }
    FirmwarePatterns: array of string;
  end;

function VendorName(VendorId: Word): string;
function PciClassName(ClassCode, Subclass, ProgrammingInterface: Byte): string;
function IdentifyGraphicsChip(VendorId, DeviceId: Word): TGraphicsChip;

implementation

uses
  SysUtils;

function VendorName(VendorId: Word): string;
begin
  case VendorId of
    $1002: Result := 'AMD (ATI)';
    $1022: Result := 'AMD';
    $8086: Result := 'Intel';
    $10DE: Result := 'NVIDIA';
    $10EC: Result := 'Realtek';
    $14E4: Result := 'Broadcom';
    $1AF4: Result := 'Red Hat (virtio)';
    $1B36: Result := 'Red Hat (QEMU)';
    $1234: Result := 'QEMU (Bochs)';
    $144D: Result := 'Samsung';
    $15B7: Result := 'SanDisk / Western Digital';
    $1C5C: Result := 'SK hynix';
    $1987: Result := 'Phison';
    $126F: Result := 'Silicon Motion';
    $1B21: Result := 'ASMedia';
    $1912: Result := 'Renesas';
    $168C: Result := 'Qualcomm Atheros';
    $17CB: Result := 'Qualcomm';
    $14C3: Result := 'MediaTek';
    $1D6A: Result := 'Aquantia / Marvell';
    $1B4B: Result := 'Marvell';
    $1106: Result := 'VIA';
    $1179: Result := 'Toshiba / Kioxia';
    $1E0F: Result := 'Kioxia';
    $2646: Result := 'Kingston';
    $1D97: Result := 'Shenzhen Longsys';
    $1DE4: Result := 'Raspberry Pi (RP1)';
  else
    Result := '';
  end;
end;

function PciClassName(ClassCode, Subclass, ProgrammingInterface: Byte): string;
begin
  Result := '';
  case ClassCode of
    $00: Result := 'unclassified device';
    $01:
      case Subclass of
        $01: Result := 'IDE controller';
        $04: Result := 'RAID controller';
        $06: if ProgrammingInterface = $01 then Result := 'SATA controller (AHCI)' else Result := 'SATA controller';
        $08: if ProgrammingInterface = $02 then Result := 'NVMe controller' else Result := 'non-volatile memory controller';
      else
        Result := 'mass storage controller';
      end;
    $02:
      case Subclass of
        $00: Result := 'Ethernet controller';
        $80: Result := 'network controller (wireless?)';
      else
        Result := 'network controller';
      end;
    $03:
      case Subclass of
        $00: Result := 'VGA compatible display controller';
        $02: Result := '3D controller';
      else
        Result := 'display controller';
      end;
    $04:
      case Subclass of
        $01: Result := 'audio device';
        $03: Result := 'HD Audio controller';
      else
        Result := 'multimedia controller';
      end;
    $05: Result := 'memory controller';
    $06:
      case Subclass of
        $00: Result := 'host bridge';
        $01: Result := 'ISA bridge';
        $04: Result := 'PCI bridge';
        $80: Result := 'bridge';
      else
        Result := 'bridge';
      end;
    $07: Result := 'communication controller';
    $08:
      case Subclass of
        $05: Result := 'SD host controller';
        $06: Result := 'IOMMU';
      else
        Result := 'system peripheral';
      end;
    $09: Result := 'input device controller';
    $0B: Result := 'processor';
    $0C:
      case Subclass of
        $03:
          case ProgrammingInterface of
            $00: Result := 'USB controller (UHCI)';
            $10: Result := 'USB controller (OHCI)';
            $20: Result := 'USB controller (EHCI)';
            $30: Result := 'USB controller (xHCI)';
            $40: Result := 'USB4 host interface';
          else
            Result := 'USB controller';
          end;
        $05: Result := 'SMBus controller';
        $80: Result := 'serial bus controller';
      else
        Result := 'serial bus controller';
      end;
    $0D: Result := 'wireless controller';
    $10: Result := 'encryption controller';
    $11: Result := 'signal processing controller';
    $12: Result := 'processing accelerator';
    $13: Result := 'non-essential instrumentation';
  end;
end;

procedure SetChip(var Chip: TGraphicsChip; const Family, Driver: string; const Patterns: array of string);
var
  Index: Integer;
begin
  Chip.Known := True;
  Chip.Family := Family;
  Chip.Driver := Driver;
  SetLength(Chip.FirmwarePatterns, Length(Patterns));
  for Index := 0 to High(Patterns) do
    Chip.FirmwarePatterns[Index] := Patterns[Index];
end;

function IdentifyAmdChip(DeviceId: Word; var Chip: TGraphicsChip): Boolean;
begin
  Result := True;
  case DeviceId of
    $73C0..$73DF:
      SetChip(Chip, 'AMD Navi 22 (RDNA 2, GC 10.3.2: RX 6700 / 6750 XT class)', 'amdgpu',
        ['amdgpu/navy_flounder_*.bin']);
    $73A0..$73BF:
      SetChip(Chip, 'AMD Navi 21 (RDNA 2, GC 10.3.0)', 'amdgpu', ['amdgpu/sienna_cichlid_*.bin']);
    $73E0..$73FF:
      SetChip(Chip, 'AMD Navi 23 (RDNA 2, GC 10.3.4)', 'amdgpu', ['amdgpu/dimgrey_cavefish_*.bin']);
    $7550..$755F:
      SetChip(Chip, 'AMD Navi 48 (RDNA 4, GC 12.0.1: RX 9070 / 9070 XT class)', 'amdgpu',
        ['amdgpu/gc_12_0_1_*.bin', 'amdgpu/psp_14_0_3_*.bin', 'amdgpu/sdma_7_0_1*.bin', 'amdgpu/smu_14_0_3*.bin',
         'amdgpu/dcn_4_0_1_dmcub*.bin', 'amdgpu/vcn_5_0_0*.bin']);
    $7590..$759F:
      SetChip(Chip, 'AMD Navi 44 (RDNA 4, GC 12.0.0)', 'amdgpu', ['amdgpu/gc_12_0_0_*.bin']);
  else
    Result := False;
  end;
end;

function IdentifyIntelChip(DeviceId: Word; var Chip: TGraphicsChip): Boolean;
begin
  Result := True;
  case DeviceId of
    $4626, $4628, $462A, $46A0..$46AF, $46B0..$46B3, $46C0..$46C3:
      SetChip(Chip, 'Intel Alder Lake-P (Xe-LP, Gen 12: Iris Xe)', 'intel',
        ['i915/adlp_dmc*.bin', 'i915/adlp_guc_*.bin', 'i915/tgl_huc*.bin']);
    $A720, $A721, $A7A0, $A7A1, $A7A8, $A7A9, $A7AA..$A7AD:
      SetChip(Chip, 'Intel Raptor Lake-P (Xe-LP, Gen 12: Iris Xe; uses Alder Lake-P''s firmware)', 'intel',
        ['i915/adlp_dmc*.bin', 'i915/adlp_guc_*.bin', 'i915/tgl_huc*.bin']);
    $9A40, $9A49, $9A59, $9A60, $9A68, $9A70, $9A78, $9AC0, $9AC9, $9AD9, $9AF8:
      SetChip(Chip, 'Intel Tiger Lake (Xe-LP, Gen 12: Iris Xe)', 'intel',
        ['i915/tgl_dmc*.bin', 'i915/tgl_guc_*.bin', 'i915/tgl_huc*.bin']);
    $4680..$4693:
      SetChip(Chip, 'Intel Alder Lake-S (Xe-LP, Gen 12)', 'intel',
        ['i915/adls_dmc*.bin', 'i915/tgl_guc_*.bin', 'i915/tgl_huc*.bin']);
  else
    Result := False;
  end;
end;

function IdentifyGraphicsChip(VendorId, DeviceId: Word): TGraphicsChip;
begin
  Result.Known := False;
  Result.Family := '';
  Result.Driver := '';
  Result.FirmwarePatterns := nil;
  case VendorId of
    $1002: IdentifyAmdChip(DeviceId, Result);
    $8086: IdentifyIntelChip(DeviceId, Result);
    $1234: SetChip(Result, 'QEMU standard VGA / bochs-display', 'bochs', []);
    $1AF4: if DeviceId = $1050 then SetChip(Result, 'virtio GPU', 'virtio-gpu', []);
  end;
end;

end.
