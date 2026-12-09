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
  The contents of libwireless.so: Wi-Fi security as both a station and
  an access point play it - RSN keys and EAPOL-Key frames, the 4-way and
  group handshakes, SAE (WPA3-Personal) and OWE (Enhanced Open), RSN
  elements, BIP, and EAP (PEAP, TTLS, TLS) for WPA2/WPA3-Enterprise,
  both the peer and an integrated server. The wireless service and the simulated access points use
  it. Compiling this unit compiles all of them.
}
unit Wpa.Contents;

{$mode objfpc}

interface

uses
  Wpa.Keys,
  Wpa.EapolKeys,
  Wpa.RsnElements,
  Wpa.Curve,
  Wpa.Sae,
  Wpa.Owe,
  Wpa.Handshake,
  Wpa.Bip,
  Wpa.MsChapV2,
  Wpa.Eap,
  Wpa.TlsTunnel,
  Wpa.EapPeer,
  Wpa.EapServer,
  Wpa.FastTransition;

implementation

end.
