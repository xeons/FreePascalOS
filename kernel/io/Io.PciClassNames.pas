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
  What a PCI function is, in words, from its class code: the names
  device nodes get ("SATA controller (AHCI)", "PCI bridge"). The PCI
  Code and ID Assignment Specification's classes, those consumer
  machines have; vendor and device names are user space's (the
  identifier database the driver service reads), never the kernel's.
}
unit Io.PciClassNames;

{$mode objfpc}

interface

{ ClassCode: class, subclass and programming interface ($010601). }
function PciClassName(ClassCode: LongWord): PChar;

implementation

type
  TClassName = record
    { Tested under Mask. }
    Code: LongWord;
    Mask: LongWord;
    Name: PChar;
  end;

const
  { Most specific first. }
  ClassNames: array[0..47] of TClassName = (
    (Code: $010601; Mask: $FFFFFF; Name: 'SATA controller (AHCI)'),
    (Code: $010802; Mask: $FFFFFF; Name: 'NVMe controller'),
    (Code: $0C0330; Mask: $FFFFFF; Name: 'USB controller (xHCI)'),
    (Code: $0C0320; Mask: $FFFFFF; Name: 'USB controller (EHCI)'),
    (Code: $0C0310; Mask: $FFFFFF; Name: 'USB controller (OHCI)'),
    (Code: $0C0300; Mask: $FFFFFF; Name: 'USB controller (UHCI)'),
    (Code: $0C0340; Mask: $FFFFFF; Name: 'USB4 host interface'),
    (Code: $060400; Mask: $FFFF00; Name: 'PCI bridge'),
    (Code: $010100; Mask: $FFFF00; Name: 'IDE controller'),
    (Code: $010600; Mask: $FFFF00; Name: 'SATA controller'),
    (Code: $010700; Mask: $FFFF00; Name: 'SAS controller'),
    (Code: $010800; Mask: $FFFF00; Name: 'Non-volatile memory controller'),
    (Code: $010000; Mask: $FFFF00; Name: 'SCSI controller'),
    (Code: $018000; Mask: $FFFF00; Name: 'Mass storage controller'),
    (Code: $020000; Mask: $FFFF00; Name: 'Ethernet controller'),
    (Code: $028000; Mask: $FFFF00; Name: 'Network controller'),
    (Code: $030000; Mask: $FFFF00; Name: 'VGA compatible controller'),
    (Code: $030200; Mask: $FFFF00; Name: '3D controller'),
    (Code: $038000; Mask: $FFFF00; Name: 'Display controller'),
    (Code: $040100; Mask: $FFFF00; Name: 'Audio device'),
    (Code: $040300; Mask: $FFFF00; Name: 'HD Audio controller'),
    (Code: $048000; Mask: $FFFF00; Name: 'Multimedia controller'),
    (Code: $050000; Mask: $FFFF00; Name: 'RAM memory'),
    (Code: $058000; Mask: $FFFF00; Name: 'Memory controller'),
    (Code: $060000; Mask: $FFFF00; Name: 'Host bridge'),
    (Code: $060100; Mask: $FFFF00; Name: 'ISA bridge'),
    (Code: $068000; Mask: $FFFF00; Name: 'Bridge'),
    (Code: $070000; Mask: $FFFF00; Name: 'Serial controller'),
    (Code: $078000; Mask: $FFFF00; Name: 'Communication controller'),
    (Code: $080000; Mask: $FFFF00; Name: 'Interrupt controller'),
    (Code: $080100; Mask: $FFFF00; Name: 'DMA controller'),
    (Code: $080200; Mask: $FFFF00; Name: 'Timer'),
    (Code: $080500; Mask: $FFFF00; Name: 'SD host controller'),
    (Code: $080600; Mask: $FFFF00; Name: 'IOMMU'),
    (Code: $088000; Mask: $FFFF00; Name: 'System peripheral'),
    (Code: $090000; Mask: $FFFF00; Name: 'Keyboard controller'),
    (Code: $0C0300; Mask: $FFFF00; Name: 'USB controller'),
    (Code: $0C0500; Mask: $FFFF00; Name: 'SMBus'),
    (Code: $0C0800; Mask: $FFFF00; Name: 'SPI controller'),
    (Code: $0C8000; Mask: $FFFF00; Name: 'Serial bus controller'),
    (Code: $0D0000; Mask: $FF0000; Name: 'Wireless controller'),
    (Code: $100000; Mask: $FF0000; Name: 'Encryption controller'),
    (Code: $110000; Mask: $FF0000; Name: 'Signal processing controller'),
    (Code: $120000; Mask: $FF0000; Name: 'Processing accelerator'),
    (Code: $130000; Mask: $FF0000; Name: 'Non-essential instrumentation'),
    (Code: $0B0000; Mask: $FF0000; Name: 'Processor'),
    (Code: $0A0000; Mask: $FF0000; Name: 'Docking station'),
    (Code: $FF0000; Mask: $FF0000; Name: 'Unassigned class'));

function PciClassName(ClassCode: LongWord): PChar;
var
  Index: Integer;
begin
  for Index := Low(ClassNames) to High(ClassNames) do
    if (ClassCode and ClassNames[Index].Mask) = ClassNames[Index].Code then
      Exit(ClassNames[Index].Name);
  Result := 'PCI device';
end;

end.
