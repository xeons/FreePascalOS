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
  What kind of slot a PCI SD host function is, and its fixes (Linux's
  drivers/mmc/host/sdhci-pci-core.c, pci_ids[] and the sdhci_pci_fixes
  of Intel's chipsets from Bay Trail on). Each of those chipsets has up
  to three functions, each wired to one thing:

    eMMC   (sdhci_intel_byt_emmc, sdhci_intel_glk_emmc; byt_emmc_probe_-
           slot): the soldered-on eMMC - non-removable, 8-bit data, a
           reset line (MMC_CAP_NONREMOVABLE, MMC_CAP_8_BIT_DATA,
           MMC_CAP_HW_RESET; sdhci_pci_int_hw_reset). On a machine
           that stores to NVMe instead the function is there but nothing
           is wired to it: its card is looked for once, as for any
           non-removable slot (Drivers.Mmc.Rescan).
    SD     (sdhci_intel_byt_sd; byt_sd_probe_slot): the SD card slot,
           removable, its card detect the controller's own here (Linux
           takes the ACPI GpioInt "cd" first, cd_override_level, and
           falls back to the controller's when there is none).
    SDIO   (sdhci_intel_byt_sdio; byt_sdio_probe_slot): an SDIO device
           (Wi-Fi), non-removable (MMC_CAP_NONREMOVABLE); SDIO cards are
           not supported, so it is looked at once and left.

  All of them take Intel's sdhci_ops (sdhci_intel_set_clock,
  sdhci_intel_set_power, sdhci_intel_set_uhs_signaling: the
  Quirk* of Drivers.Sdhci.Host); Apollo Lake's and Bay Trail's SD slot
  waits 15 ms after its power goes off. SDHCI_QUIRK2_PRESET_VALUE_BROKEN
  holds anyway (preset values are never enabled), and NO_ENDATTR_IN_-
  NOPDESC too (ADMA2 tables here end on a transfer descriptor). Not
  done: the LTR and DSM settings, tuning (HS200/HS400 and UHS-I are not
  used), drive strength, command queueing (CQHCI), the 1 MHz data
  timeout clock of Braswell's eMMC (the longest timeout is used), and
  National Instruments' Bay Trail SDIO board (its MXFQ). The older
  Intel functions (Moorestown, Medfield, Clovertrail, Merrifield,
  Quark, the PCH's SDIO) keep the generic driver.
}
unit Drivers.Sdhci.PciSlots;

{$mode objfpc}

interface

type
  TSdhciPciSlotKind = (PciSlotGeneric, PciSlotEmmc, PciSlotSd, PciSlotSdio);

  TSdhciPciSlotFixes = record
    Kind: TSdhciPciSlotKind;
    { The chipset ("Gemini Lake"), nil for a generic slot. }
    Family: PChar;
    { Drivers.Sdhci.Host's Quirk* to add. }
    QuirkFlags: LongWord;
    { Drivers.Mmc.Host's MmcCap* to add. }
    MmcCapabilities: LongWord;
  end;

{ The kind and fixes of the function VendorId:DeviceId (a generic slot,
  no fixes, if it is none of Intel's listed). }
procedure FindPciSlotFixes(VendorId, DeviceId: Word; out Fixes: TSdhciPciSlotFixes);
{ "eMMC", "SD", "SDIO"; nil for a generic slot. }
function PciSlotKindText(Kind: TSdhciPciSlotKind): PChar;

implementation

uses
  Drivers.Mmc.Host,
  Drivers.Sdhci.Host;

const
  IntelVendorId = $8086;
  IntelOperations = QuirkIntelClockStop or QuirkIntelPowerRetry or QuirkHighSpeedAsSdr25;

type
  TIntelSlot = record
    DeviceId: Word;
    Kind: TSdhciPciSlotKind;
    Family: PChar;
  end;

const
  { pci_ids[] (sdhci-pci.h's PCI_DEVICE_ID_INTEL_*), the byt and glk
    fixes. }
  IntelSlots: array[0..38] of TIntelSlot = (
    (DeviceId: $0F14; Kind: PciSlotEmmc; Family: 'Bay Trail'),
    (DeviceId: $0F50; Kind: PciSlotEmmc; Family: 'Bay Trail'),
    (DeviceId: $0F15; Kind: PciSlotSdio; Family: 'Bay Trail'),
    (DeviceId: $0F16; Kind: PciSlotSd; Family: 'Bay Trail'),
    (DeviceId: $2294; Kind: PciSlotEmmc; Family: 'Braswell'),
    (DeviceId: $2295; Kind: PciSlotSdio; Family: 'Braswell'),
    (DeviceId: $2296; Kind: PciSlotSd; Family: 'Braswell'),
    (DeviceId: $9D2B; Kind: PciSlotEmmc; Family: 'Sunrise Point'),
    (DeviceId: $9D2C; Kind: PciSlotSdio; Family: 'Sunrise Point'),
    (DeviceId: $9D2D; Kind: PciSlotSd; Family: 'Sunrise Point'),
    (DeviceId: $19DB; Kind: PciSlotEmmc; Family: 'Denverton'),
    (DeviceId: $18DB; Kind: PciSlotEmmc; Family: 'Cedar Fork'),
    (DeviceId: $0ACC; Kind: PciSlotEmmc; Family: 'Broxton'),
    (DeviceId: $0AD0; Kind: PciSlotSdio; Family: 'Broxton'),
    (DeviceId: $0ACA; Kind: PciSlotSd; Family: 'Broxton'),
    (DeviceId: $1ACC; Kind: PciSlotEmmc; Family: 'Broxton-M'),
    (DeviceId: $1AD0; Kind: PciSlotSdio; Family: 'Broxton-M'),
    (DeviceId: $1ACA; Kind: PciSlotSd; Family: 'Broxton-M'),
    (DeviceId: $5ACC; Kind: PciSlotEmmc; Family: 'Apollo Lake'),
    (DeviceId: $5AD0; Kind: PciSlotSdio; Family: 'Apollo Lake'),
    (DeviceId: $5ACA; Kind: PciSlotSd; Family: 'Apollo Lake'),
    (DeviceId: $31CC; Kind: PciSlotEmmc; Family: 'Gemini Lake'),
    (DeviceId: $31D0; Kind: PciSlotSdio; Family: 'Gemini Lake'),
    (DeviceId: $31CA; Kind: PciSlotSd; Family: 'Gemini Lake'),
    (DeviceId: $9DC4; Kind: PciSlotEmmc; Family: 'Cannon Point'),
    (DeviceId: $9DF5; Kind: PciSlotSd; Family: 'Cannon Point'),
    (DeviceId: $A375; Kind: PciSlotSd; Family: 'Cannon Point-H'),
    (DeviceId: $34C4; Kind: PciSlotEmmc; Family: 'Ice Lake'),
    (DeviceId: $34F8; Kind: PciSlotSd; Family: 'Ice Lake'),
    (DeviceId: $4B47; Kind: PciSlotEmmc; Family: 'Elkhart Lake'),
    (DeviceId: $4B48; Kind: PciSlotSd; Family: 'Elkhart Lake'),
    (DeviceId: $02C4; Kind: PciSlotEmmc; Family: 'Comet Lake'),
    (DeviceId: $02F5; Kind: PciSlotSd; Family: 'Comet Lake'),
    (DeviceId: $06F5; Kind: PciSlotSd; Family: 'Comet Lake-H'),
    (DeviceId: $4DC4; Kind: PciSlotEmmc; Family: 'Jasper Lake'),
    (DeviceId: $4DF8; Kind: PciSlotSd; Family: 'Jasper Lake'),
    (DeviceId: $98C4; Kind: PciSlotEmmc; Family: 'Lakefield'),
    (DeviceId: $98F8; Kind: PciSlotSd; Family: 'Lakefield'),
    (DeviceId: $54C4; Kind: PciSlotEmmc; Family: 'Alder Lake'));

procedure ApplyKind(constref Slot: TIntelSlot; out Fixes: TSdhciPciSlotFixes);
begin
  Fixes.Kind := Slot.Kind;
  Fixes.Family := Slot.Family;
  Fixes.QuirkFlags := IntelOperations;
  Fixes.MmcCapabilities := 0;
  case Slot.Kind of
    PciSlotEmmc:
      begin
        Fixes.QuirkFlags := Fixes.QuirkFlags or QuirkIntelHardwareReset;
        Fixes.MmcCapabilities := MmcCapNonRemovable or MmcCapEightBitData or MmcCapHardwareReset;
      end;
    PciSlotSdio:
      Fixes.MmcCapabilities := MmcCapNonRemovable;
    PciSlotSd:
      if (Slot.DeviceId = $5ACA) or (Slot.DeviceId = $0F16) then
        Fixes.QuirkFlags := Fixes.QuirkFlags or QuirkPowerOffDelay;
  end;
end;

procedure FindPciSlotFixes(VendorId, DeviceId: Word; out Fixes: TSdhciPciSlotFixes);
var
  Index: Integer;
begin
  Fixes.Kind := PciSlotGeneric;
  Fixes.Family := nil;
  Fixes.QuirkFlags := 0;
  Fixes.MmcCapabilities := 0;
  if VendorId <> IntelVendorId then
    Exit;
  for Index := 0 to High(IntelSlots) do
    if IntelSlots[Index].DeviceId = DeviceId then
    begin
      ApplyKind(IntelSlots[Index], Fixes);
      Exit;
    end;
end;

function PciSlotKindText(Kind: TSdhciPciSlotKind): PChar;
begin
  case Kind of
    PciSlotEmmc: Result := 'eMMC';
    PciSlotSd: Result := 'SD';
    PciSlotSdio: Result := 'SDIO';
  else
    Result := nil;
  end;
end;

end.
