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
  What graphics devices have here beyond Linux's interface
  (docs/Graphics.md): the ioctl that tells which node and device a handle
  is (Linux programs read that from st_rdev and sysfs), and the values
  that Linux keeps out of its kernel headers but programs need (libdrm
  defines them as enumerations of its own: the plane types of the "type"
  property, a connector's status, its subpixel order), under names of
  their own so they never meet libdrm's. It stands alone (its C header
  is included beside libdrm's own drm.h, so it does not include the
  generated one). Included by the unit Abi.Graphics.
}
const
  { This system's ioctls: numbers F0h-FFh of type 'd' (100), read by the
    program (2 in bits 30-31), the record's size in bits 16-29. }
  DrmFposIoctlRead = LongWord(2) shl 30;
  DrmIoctlFposGetNode = DrmFposIoctlRead or (48 shl 16) or (100 shl 8) or $F0;

  { TDrmFposNode.NodeKind: the primary node (cardN) or the render node
    (renderD128 + N). }
  DrmNodeKindPrimary = 0;
  DrmNodeKindRender = 2;
  { The first render node's minor. }
  DrmRenderMinorBase = 128;

  { TDrmFposNode.Bus. }
  DrmNodeBusPci = 0;
  DrmNodeBusPlatform = 2;

  { The values of a plane's "type" property. }
  DrmPlaneTypeOverlay = 0;
  DrmPlaneTypePrimary = 1;
  DrmPlaneTypeCursor = 2;

  { TDrmModeGetConnector.Connection. }
  DrmConnectionConnected = 1;
  DrmConnectionDisconnected = 2;
  DrmConnectionUnknown = 3;

  { TDrmModeGetConnector.Subpixel. }
  DrmSubpixelUnknown = 1;
  DrmSubpixelHorizontalRgb = 2;
  DrmSubpixelHorizontalBgr = 3;
  DrmSubpixelVerticalRgb = 4;
  DrmSubpixelVerticalBgr = 5;
  DrmSubpixelNone = 6;

  { The i915 driver's GETPARAM values of this system (Linux shows these
    in sysfs: gt_act_freq_mhz, gt_cur_freq_mhz, gt_min/max_freq_mhz,
    gt_RP0/RP1/RPn_freq_mhz, rc6_residency_ms), far above Linux's own
    parameter numbers: the GT's frequencies in MHz and RC6 residency. }
  DrmFposI915ParamActualFrequency = $46500000;
  DrmFposI915ParamRequestedFrequency = $46500001;
  DrmFposI915ParamMinimumFrequency = $46500002;
  DrmFposI915ParamMaximumFrequency = $46500003;
  DrmFposI915ParamRp0Frequency = $46500004;
  DrmFposI915ParamRpnFrequency = $46500005;
  DrmFposI915ParamRp1Frequency = $46500006;
  DrmFposI915ParamRc6ResidencyMs = $46500007;

type
  TDrmFposNode = record
    { DrmNodeKind*. }
    NodeKind: LongWord;
    Minor: LongWord;
    { DrmNodeBus*. }
    Bus: LongWord;
    PciDomain: LongWord;
    PciBus: Byte;
    PciDevice: Byte;
    PciFunction: Byte;
    PciRevision: Byte;
    VendorId: Word;
    DeviceId: Word;
    SubvendorId: Word;
    SubdeviceId: Word;
    { The minor of the other node of the same device (-1: none). }
    OtherMinor: LongInt;
    Reserved: array[0..3] of LongWord;
  end;
