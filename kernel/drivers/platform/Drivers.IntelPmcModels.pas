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
  intel_pmc_core_ids (Linux 7.3.7's drivers/platform/x86/intel/pmc/core.c)
  with the models of arch/x86/include/asm/intel-family.h, written by
  scripts/intel-pmc-maps.py. Do not edit; run the script again.
}
unit Drivers.IntelPmcModels;

{$mode objfpc}

interface

uses
  Drivers.IntelPmcTypes,
  Drivers.IntelPmcSpt,
  Drivers.IntelPmcCnp,
  Drivers.IntelPmcIcl,
  Drivers.IntelPmcTgl,
  Drivers.IntelPmcAdl,
  Drivers.IntelPmcMtl,
  Drivers.IntelPmcArl,
  Drivers.IntelPmcLnl,
  Drivers.IntelPmcPtl,
  Drivers.IntelPmcWcl,
  Drivers.IntelPmcNvl;

const
  PmcCpuModels: array[0..29] of TPmcCpuModel = (
    (Family: 6; Model: $4E; Info: @SptPmcDev),  { INTEL_SKYLAKE_L }
    (Family: 6; Model: $5E; Info: @SptPmcDev),  { INTEL_SKYLAKE }
    (Family: 6; Model: $8E; Info: @SptPmcDev),  { INTEL_KABYLAKE_L }
    (Family: 6; Model: $9E; Info: @SptPmcDev),  { INTEL_KABYLAKE }
    (Family: 6; Model: $66; Info: @CnpPmcDev),  { INTEL_CANNONLAKE_L }
    (Family: 6; Model: $7E; Info: @IclPmcDev),  { INTEL_ICELAKE_L }
    (Family: 6; Model: $9D; Info: @IclPmcDev),  { INTEL_ICELAKE_NNPI }
    (Family: 6; Model: $A5; Info: @CnpPmcDev),  { INTEL_COMETLAKE }
    (Family: 6; Model: $A6; Info: @CnpPmcDev),  { INTEL_COMETLAKE_L }
    (Family: 6; Model: $8C; Info: @TglLPmcDev),  { INTEL_TIGERLAKE_L }
    (Family: 6; Model: $8D; Info: @TglPmcDev),  { INTEL_TIGERLAKE }
    (Family: 6; Model: $96; Info: @TglLPmcDev),  { INTEL_ATOM_TREMONT }
    (Family: 6; Model: $9C; Info: @IclPmcDev),  { INTEL_ATOM_TREMONT_L }
    (Family: 6; Model: $A7; Info: @TglPmcDev),  { INTEL_ROCKETLAKE }
    (Family: 6; Model: $9A; Info: @TglLPmcDev),  { INTEL_ALDERLAKE_L }
    (Family: 6; Model: $BE; Info: @TglLPmcDev),  { INTEL_ATOM_GRACEMONT }
    (Family: 6; Model: $97; Info: @AdlPmcDev),  { INTEL_ALDERLAKE }
    (Family: 6; Model: $BA; Info: @TglLPmcDev),  { INTEL_RAPTORLAKE_P }
    (Family: 6; Model: $B7; Info: @AdlPmcDev),  { INTEL_RAPTORLAKE }
    (Family: 6; Model: $BF; Info: @AdlPmcDev),  { INTEL_RAPTORLAKE_S }
    (Family: 6; Model: $D7; Info: @AdlPmcDev),  { INTEL_BARTLETTLAKE }
    (Family: 6; Model: $AA; Info: @MtlPmcDev),  { INTEL_METEORLAKE_L }
    (Family: 6; Model: $C6; Info: @ArlPmcDev),  { INTEL_ARROWLAKE }
    (Family: 6; Model: $C5; Info: @ArlHPmcDev),  { INTEL_ARROWLAKE_H }
    (Family: 6; Model: $B5; Info: @ArlHPmcDev),  { INTEL_ARROWLAKE_U }
    (Family: 6; Model: $BD; Info: @LnlPmcDev),  { INTEL_LUNARLAKE_M }
    (Family: 6; Model: $CC; Info: @PtlPmcDev),  { INTEL_PANTHERLAKE_L }
    (Family: 6; Model: $D5; Info: @WclPmcDev),  { INTEL_WILDCATLAKE_L }
    (Family: 18; Model: $01; Info: @NvlSPmcDev),  { INTEL_NOVALAKE }
    (Family: 18; Model: $03; Info: @NvlHPmcDev));  { INTEL_NOVALAKE_L }

implementation

end.
