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
  Realtek's PCI Express card readers (rtsx_pci, U5): the RTS5260's own registers and values,
  every #define of Linux 7.3.7's drivers/misc/cardreader/rts5260.h
  that is a constant, generated from the source (its values exactly as
  there). The names are Linux's in CamelCase (RTSX_HCBAR is RtsxHcbar;
  a name Linux begins with an underscore, such as the second PHY's
  _PHY_FLD0, begins with Alternate), so each one is found in Linux by
  its comment; the function-like macros are routines of the units that
  use them.
}
unit RtsxPci.Rts5260Registers;

{$mode objfpc}

interface

uses
  RtsxPci.Registers;

const
  { RTS5260_DVCC_CTRL }
  Rts5260DvccCtrl = $FF73;
  { RTS5260_DVCC_OCP_EN }
  Rts5260DvccOcpEn = ($01 shl 7);
  { RTS5260_DVCC_OCP_THD_MASK }
  Rts5260DvccOcpThdMask = ($07 shl 4);
  { RTS5260_DVCC_POWERON }
  Rts5260DvccPoweron = ($01 shl 3);
  { RTS5260_DVCC_OCP_CL_EN }
  Rts5260DvccOcpClEn = ($01 shl 2);
  { RTS5260_DVIO_CTRL }
  Rts5260DvioCtrl = $FF75;
  { RTS5260_DVIO_OCP_EN }
  Rts5260DvioOcpEn = ($01 shl 7);
  { RTS5260_DVIO_OCP_THD_MASK }
  Rts5260DvioOcpThdMask = ($07 shl 4);
  { RTS5260_DVIO_POWERON }
  Rts5260DvioPoweron = ($01 shl 3);
  { RTS5260_DVIO_OCP_CL_EN }
  Rts5260DvioOcpClEn = ($01 shl 2);
  { RTS5260_DV331812_CFG }
  Rts5260Dv331812Cfg = $FF71;
  { RTS5260_DV331812_OCP_EN }
  Rts5260Dv331812OcpEn = ($01 shl 7);
  { RTS5260_DV331812_OCP_THD_MASK }
  Rts5260Dv331812OcpThdMask = ($07 shl 4);
  { RTS5260_DV331812_POWERON }
  Rts5260Dv331812Poweron = ($01 shl 3);
  { RTS5260_DV331812_SEL }
  Rts5260Dv331812Sel = ($01 shl 2);
  { RTS5260_DV331812_VDD1 }
  Rts5260Dv331812Vdd1 = ($01 shl 2);
  { RTS5260_DV331812_VDD2 }
  Rts5260Dv331812Vdd2 = ($00 shl 2);
  { RTS5260_DV331812_OCP_THD_120 }
  Rts5260Dv331812OcpThd120 = ($00 shl 4);
  { RTS5260_DV331812_OCP_THD_140 }
  Rts5260Dv331812OcpThd140 = ($01 shl 4);
  { RTS5260_DV331812_OCP_THD_160 }
  Rts5260Dv331812OcpThd160 = ($02 shl 4);
  { RTS5260_DV331812_OCP_THD_180 }
  Rts5260Dv331812OcpThd180 = ($03 shl 4);
  { RTS5260_DV331812_OCP_THD_210 }
  Rts5260Dv331812OcpThd210 = ($04 shl 4);
  { RTS5260_DV331812_OCP_THD_240 }
  Rts5260Dv331812OcpThd240 = ($05 shl 4);
  { RTS5260_DV331812_OCP_THD_270 }
  Rts5260Dv331812OcpThd270 = ($06 shl 4);
  { RTS5260_DV331812_OCP_THD_300 }
  Rts5260Dv331812OcpThd300 = ($07 shl 4);
  { RTS5260_DVIO_OCP_THD_250 }
  Rts5260DvioOcpThd250 = ($00 shl 4);
  { RTS5260_DVIO_OCP_THD_300 }
  Rts5260DvioOcpThd300 = ($01 shl 4);
  { RTS5260_DVIO_OCP_THD_350 }
  Rts5260DvioOcpThd350 = ($02 shl 4);
  { RTS5260_DVIO_OCP_THD_400 }
  Rts5260DvioOcpThd400 = ($03 shl 4);
  { RTS5260_DVIO_OCP_THD_450 }
  Rts5260DvioOcpThd450 = ($04 shl 4);
  { RTS5260_DVIO_OCP_THD_500 }
  Rts5260DvioOcpThd500 = ($05 shl 4);
  { RTS5260_DVIO_OCP_THD_550 }
  Rts5260DvioOcpThd550 = ($06 shl 4);
  { RTS5260_DVIO_OCP_THD_600 }
  Rts5260DvioOcpThd600 = ($07 shl 4);
  { RTS5260_DVCC_OCP_THD_550 }
  Rts5260DvccOcpThd550 = ($00 shl 4);
  { RTS5260_DVCC_OCP_THD_970 }
  Rts5260DvccOcpThd970 = ($05 shl 4);

implementation

end.
