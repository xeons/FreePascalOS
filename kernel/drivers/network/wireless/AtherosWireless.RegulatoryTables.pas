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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k) and its shared ath regulatory
  tables (drivers/net/wireless/ath/regd_common.h), licensed ISC:

  Copyright (c) 2008-2009 Atheros Communications Inc.
  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  The ath regulatory tables (regd_common.h): the EEPROM's regulatory
  domain pairs (regDomainPairs: the pair, its 5 GHz and its 2 GHz
  conformance test limit groups) and the countries (allCountries: the
  country code the EEPROM may name, the pair it maps to, the ISO name).
  Generated from Linux 7.3.7's regd_common.h by compiling it: the order
  and every value are Linux's.
}
unit AtherosWireless.RegulatoryTables;

{$mode objfpc}

interface

type
  TAtherosRegulatoryPair = record
    Domain: Word;
    Control5Ghz: Word;
    Control2Ghz: Word;
  end;

  TAtherosCountry = record
    Code: Word;
    Domain: Word;
    Name: array[0..1] of Char;
  end;

const
  AtherosRegulatoryPairCount = 113;
  AtherosCountryCount = 194;

  AtherosRegulatoryPairs: array[0..AtherosRegulatoryPairCount - 1] of TAtherosRegulatoryPair = (
    (Domain: $0000; Control5Ghz: $1FF; Control2Ghz: $1FF),
    (Domain: $0003; Control5Ghz: $FF; Control2Ghz: $30),
    (Domain: $0007; Control5Ghz: $FF; Control2Ghz: $30),
    (Domain: $0008; Control5Ghz: $FF; Control2Ghz: $30),
    (Domain: $0020; Control5Ghz: $10; Control2Ghz: $10),
    (Domain: $0021; Control5Ghz: $10; Control2Ghz: $30),
    (Domain: $0022; Control5Ghz: $10; Control2Ghz: $30),
    (Domain: $003A; Control5Ghz: $10; Control2Ghz: $10),
    (Domain: $003B; Control5Ghz: $10; Control2Ghz: $30),
    (Domain: $003F; Control5Ghz: $10; Control2Ghz: $30),
    (Domain: $0012; Control5Ghz: $10; Control2Ghz: $10),
    (Domain: $0013; Control5Ghz: $10; Control2Ghz: $10),
    (Domain: $0014; Control5Ghz: $10; Control2Ghz: $10),
    (Domain: $0023; Control5Ghz: $10; Control2Ghz: $30),
    (Domain: $0037; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $0035; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $0036; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $0030; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $0039; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $0034; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $003D; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $003E; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $0032; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $0031; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $0011; Control5Ghz: $10; Control2Ghz: $30),
    (Domain: $0010; Control5Ghz: $10; Control2Ghz: $10),
    (Domain: $0052; Control5Ghz: $10; Control2Ghz: $30),
    (Domain: $0045; Control5Ghz: $10; Control2Ghz: $30),
    (Domain: $004D; Control5Ghz: $10; Control2Ghz: $10),
    (Domain: $0047; Control5Ghz: $10; Control2Ghz: $30),
    (Domain: $0042; Control5Ghz: $10; Control2Ghz: $30),
    (Domain: $0058; Control5Ghz: $10; Control2Ghz: $30),
    (Domain: $005A; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $005B; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $005D; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $005E; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $005F; Control5Ghz: $30; Control2Ghz: $30),
    (Domain: $0050; Control5Ghz: $10; Control2Ghz: $10),
    (Domain: $005C; Control5Ghz: $10; Control2Ghz: $10),
    (Domain: $0055; Control5Ghz: $10; Control2Ghz: $30),
    (Domain: $0056; Control5Ghz: $10; Control2Ghz: $30),
    (Domain: $0049; Control5Ghz: $10; Control2Ghz: $FF),
    (Domain: $0040; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0041; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0048; Control5Ghz: $40; Control2Ghz: $10),
    (Domain: $004A; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $004B; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $004C; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0043; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00F0; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0080; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00F1; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0081; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0082; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00F2; Control5Ghz: $40; Control2Ghz: $10),
    (Domain: $00F3; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0083; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00F4; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0084; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0085; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00F5; Control5Ghz: $40; Control2Ghz: $10),
    (Domain: $0086; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0087; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0088; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0089; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00F8; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $008A; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $008B; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00F9; Control5Ghz: $40; Control2Ghz: $10),
    (Domain: $008C; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00FA; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $008D; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $008E; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00FB; Control5Ghz: $40; Control2Ghz: $10),
    (Domain: $008F; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0090; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0091; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00F6; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00FC; Control5Ghz: $40; Control2Ghz: $10),
    (Domain: $00FD; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00FF; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00FE; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00F7; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00D0; Control5Ghz: $40; Control2Ghz: $10),
    (Domain: $00D1; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00D3; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00D2; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00D4; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00D5; Control5Ghz: $40; Control2Ghz: $10),
    (Domain: $00D6; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00D8; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00D7; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00D9; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00DA; Control5Ghz: $40; Control2Ghz: $10),
    (Domain: $00DB; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00DD; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00DC; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $00DE; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0092; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0093; Control5Ghz: $40; Control2Ghz: $40),
    (Domain: $0060; Control5Ghz: $FF; Control2Ghz: $FF),
    (Domain: $0061; Control5Ghz: $FF; Control2Ghz: $FF),
    (Domain: $0062; Control5Ghz: $FF; Control2Ghz: $FF),
    (Domain: $0063; Control5Ghz: $FF; Control2Ghz: $FF),
    (Domain: $0064; Control5Ghz: $FF; Control2Ghz: $FF),
    (Domain: $0065; Control5Ghz: $FF; Control2Ghz: $FF),
    (Domain: $0066; Control5Ghz: $FF; Control2Ghz: $FF),
    (Domain: $0067; Control5Ghz: $FF; Control2Ghz: $FF),
    (Domain: $0068; Control5Ghz: $FF; Control2Ghz: $FF),
    (Domain: $0069; Control5Ghz: $FF; Control2Ghz: $FF),
    (Domain: $006A; Control5Ghz: $FF; Control2Ghz: $FF),
    (Domain: $006B; Control5Ghz: $FF; Control2Ghz: $FF),
    (Domain: $006C; Control5Ghz: $FF; Control2Ghz: $FF));

  AtherosCountries: array[0..AtherosCountryCount - 1] of TAtherosCountry = (
    (Code: 511; Domain: $0000; Name: 'DB'),
    (Code: 0; Domain: $0010; Name: 'CO'),
    (Code: 8; Domain: $0037; Name: 'AL'),
    (Code: 12; Domain: $005A; Name: 'DZ'),
    (Code: 32; Domain: $003B; Name: 'AR'),
    (Code: 51; Domain: $0030; Name: 'AM'),
    (Code: 533; Domain: $0037; Name: 'AW'),
    (Code: 36; Domain: $003B; Name: 'AU'),
    (Code: 5000; Domain: $0023; Name: 'AU'),
    (Code: 40; Domain: $0037; Name: 'AT'),
    (Code: 31; Domain: $0030; Name: 'AZ'),
    (Code: 44; Domain: $003B; Name: 'BS'),
    (Code: 48; Domain: $005B; Name: 'BH'),
    (Code: 50; Domain: $0052; Name: 'BD'),
    (Code: 52; Domain: $0021; Name: 'BB'),
    (Code: 112; Domain: $0037; Name: 'BY'),
    (Code: 56; Domain: $0037; Name: 'BE'),
    (Code: 5002; Domain: $0030; Name: 'BL'),
    (Code: 84; Domain: $0055; Name: 'BZ'),
    (Code: 60; Domain: $003A; Name: 'BM'),
    (Code: 68; Domain: $0055; Name: 'BO'),
    (Code: 70; Domain: $0037; Name: 'BA'),
    (Code: 76; Domain: $003B; Name: 'BR'),
    (Code: 96; Domain: $005B; Name: 'BN'),
    (Code: 100; Domain: $0037; Name: 'BG'),
    (Code: 116; Domain: $0037; Name: 'KH'),
    (Code: 124; Domain: $003A; Name: 'CA'),
    (Code: 5001; Domain: $0014; Name: 'CA'),
    (Code: 152; Domain: $005B; Name: 'CL'),
    (Code: 156; Domain: $0052; Name: 'CN'),
    (Code: 170; Domain: $003B; Name: 'CO'),
    (Code: 188; Domain: $0011; Name: 'CR'),
    (Code: 191; Domain: $0037; Name: 'HR'),
    (Code: 196; Domain: $0037; Name: 'CY'),
    (Code: 203; Domain: $0037; Name: 'CZ'),
    (Code: 208; Domain: $0037; Name: 'DK'),
    (Code: 214; Domain: $0010; Name: 'DO'),
    (Code: 218; Domain: $0011; Name: 'EC'),
    (Code: 818; Domain: $0036; Name: 'EG'),
    (Code: 222; Domain: $0011; Name: 'SV'),
    (Code: 233; Domain: $0037; Name: 'EE'),
    (Code: 246; Domain: $0037; Name: 'FI'),
    (Code: 250; Domain: $0037; Name: 'FR'),
    (Code: 268; Domain: $0030; Name: 'GE'),
    (Code: 276; Domain: $0037; Name: 'DE'),
    (Code: 300; Domain: $0037; Name: 'GR'),
    (Code: 304; Domain: $0037; Name: 'GL'),
    (Code: 308; Domain: $003A; Name: 'GD'),
    (Code: 316; Domain: $0010; Name: 'GU'),
    (Code: 320; Domain: $0010; Name: 'GT'),
    (Code: 332; Domain: $0037; Name: 'HT'),
    (Code: 340; Domain: $003B; Name: 'HN'),
    (Code: 344; Domain: $003B; Name: 'HK'),
    (Code: 348; Domain: $0037; Name: 'HU'),
    (Code: 352; Domain: $0037; Name: 'IS'),
    (Code: 356; Domain: $005B; Name: 'IN'),
    (Code: 360; Domain: $0003; Name: 'ID'),
    (Code: 364; Domain: $0052; Name: 'IR'),
    (Code: 372; Domain: $0037; Name: 'IE'),
    (Code: 376; Domain: $0036; Name: 'IL'),
    (Code: 380; Domain: $0037; Name: 'IT'),
    (Code: 388; Domain: $003B; Name: 'JM'),
    (Code: 392; Domain: $0040; Name: 'JP'),
    (Code: 393; Domain: $0041; Name: 'JP'),
    (Code: 394; Domain: $0048; Name: 'JP'),
    (Code: 395; Domain: $0043; Name: 'JP'),
    (Code: 396; Domain: $004A; Name: 'JP'),
    (Code: 397; Domain: $004B; Name: 'JP'),
    (Code: 4006; Domain: $004C; Name: 'JP'),
    (Code: 4007; Domain: $0080; Name: 'JP'),
    (Code: 4008; Domain: $0081; Name: 'JP'),
    (Code: 4009; Domain: $0082; Name: 'JP'),
    (Code: 4010; Domain: $0083; Name: 'JP'),
    (Code: 4011; Domain: $0084; Name: 'JP'),
    (Code: 4012; Domain: $0085; Name: 'JP'),
    (Code: 4013; Domain: $0086; Name: 'JP'),
    (Code: 4014; Domain: $0087; Name: 'JP'),
    (Code: 4015; Domain: $0088; Name: 'JP'),
    (Code: 4016; Domain: $0089; Name: 'JP'),
    (Code: 4017; Domain: $008A; Name: 'JP'),
    (Code: 4018; Domain: $008B; Name: 'JP'),
    (Code: 4019; Domain: $008C; Name: 'JP'),
    (Code: 4020; Domain: $008D; Name: 'JP'),
    (Code: 4021; Domain: $008E; Name: 'JP'),
    (Code: 4022; Domain: $008F; Name: 'JP'),
    (Code: 4023; Domain: $0090; Name: 'JP'),
    (Code: 4024; Domain: $0091; Name: 'JP'),
    (Code: 4025; Domain: $00F0; Name: 'JP'),
    (Code: 4026; Domain: $00F1; Name: 'JP'),
    (Code: 4027; Domain: $00F2; Name: 'JP'),
    (Code: 4028; Domain: $00F4; Name: 'JP'),
    (Code: 4029; Domain: $00F5; Name: 'JP'),
    (Code: 4030; Domain: $00F8; Name: 'JP'),
    (Code: 4031; Domain: $00F9; Name: 'JP'),
    (Code: 4032; Domain: $00FA; Name: 'JP'),
    (Code: 4033; Domain: $00FB; Name: 'JP'),
    (Code: 4034; Domain: $00F6; Name: 'JP'),
    (Code: 4035; Domain: $00F7; Name: 'JP'),
    (Code: 4036; Domain: $00F3; Name: 'JP'),
    (Code: 4037; Domain: $00FC; Name: 'JP'),
    (Code: 4038; Domain: $00FD; Name: 'JP'),
    (Code: 4039; Domain: $00FE; Name: 'JP'),
    (Code: 4040; Domain: $00FF; Name: 'JP'),
    (Code: 4041; Domain: $00D0; Name: 'JP'),
    (Code: 4042; Domain: $00D1; Name: 'JP'),
    (Code: 4043; Domain: $00D2; Name: 'JP'),
    (Code: 4044; Domain: $00D3; Name: 'JP'),
    (Code: 4045; Domain: $00D4; Name: 'JP'),
    (Code: 4046; Domain: $00D5; Name: 'JP'),
    (Code: 4047; Domain: $00D6; Name: 'JP'),
    (Code: 4048; Domain: $00D7; Name: 'JP'),
    (Code: 4049; Domain: $00D8; Name: 'JP'),
    (Code: 4050; Domain: $00D9; Name: 'JP'),
    (Code: 4051; Domain: $00DA; Name: 'JP'),
    (Code: 4052; Domain: $00DB; Name: 'JP'),
    (Code: 4053; Domain: $00DC; Name: 'JP'),
    (Code: 4054; Domain: $00DD; Name: 'JP'),
    (Code: 4057; Domain: $00DE; Name: 'JP'),
    (Code: 4058; Domain: $0092; Name: 'JP'),
    (Code: 4059; Domain: $0093; Name: 'JP'),
    (Code: 400; Domain: $0035; Name: 'JO'),
    (Code: 398; Domain: $0003; Name: 'KZ'),
    (Code: 404; Domain: $0052; Name: 'KE'),
    (Code: 408; Domain: $005E; Name: 'KP'),
    (Code: 410; Domain: $005E; Name: 'KR'),
    (Code: 411; Domain: $0045; Name: 'K2'),
    (Code: 412; Domain: $005E; Name: 'K3'),
    (Code: 413; Domain: $005F; Name: 'K4'),
    (Code: 414; Domain: $0036; Name: 'KW'),
    (Code: 428; Domain: $0037; Name: 'LV'),
    (Code: 422; Domain: $0003; Name: 'LB'),
    (Code: 438; Domain: $0037; Name: 'LI'),
    (Code: 440; Domain: $0037; Name: 'LT'),
    (Code: 442; Domain: $0037; Name: 'LU'),
    (Code: 446; Domain: $0021; Name: 'MO'),
    (Code: 807; Domain: $0037; Name: 'MK'),
    (Code: 458; Domain: $0011; Name: 'MY'),
    (Code: 470; Domain: $0037; Name: 'MT'),
    (Code: 480; Domain: $0037; Name: 'MU'),
    (Code: 484; Domain: $0010; Name: 'MX'),
    (Code: 492; Domain: $0030; Name: 'MC'),
    (Code: 499; Domain: $0037; Name: 'ME'),
    (Code: 504; Domain: $0042; Name: 'MA'),
    (Code: 524; Domain: $0052; Name: 'NP'),
    (Code: 528; Domain: $0037; Name: 'NL'),
    (Code: 530; Domain: $0037; Name: 'AN'),
    (Code: 554; Domain: $003F; Name: 'NZ'),
    (Code: 558; Domain: $003A; Name: 'NI'),
    (Code: 578; Domain: $0037; Name: 'NO'),
    (Code: 512; Domain: $003B; Name: 'OM'),
    (Code: 586; Domain: $0003; Name: 'PK'),
    (Code: 591; Domain: $0010; Name: 'PA'),
    (Code: 598; Domain: $0011; Name: 'PG'),
    (Code: 600; Domain: $003B; Name: 'PY'),
    (Code: 604; Domain: $003B; Name: 'PE'),
    (Code: 608; Domain: $003B; Name: 'PH'),
    (Code: 616; Domain: $0037; Name: 'PL'),
    (Code: 620; Domain: $0037; Name: 'PT'),
    (Code: 630; Domain: $0010; Name: 'PR'),
    (Code: 634; Domain: $0052; Name: 'QA'),
    (Code: 642; Domain: $0037; Name: 'RO'),
    (Code: 643; Domain: $003D; Name: 'RU'),
    (Code: 682; Domain: $0003; Name: 'SA'),
    (Code: 688; Domain: $0037; Name: 'RS'),
    (Code: 891; Domain: $0037; Name: 'CS'),
    (Code: 702; Domain: $003B; Name: 'SG'),
    (Code: 703; Domain: $0037; Name: 'SK'),
    (Code: 705; Domain: $0037; Name: 'SI'),
    (Code: 710; Domain: $003B; Name: 'ZA'),
    (Code: 724; Domain: $0037; Name: 'ES'),
    (Code: 144; Domain: $003B; Name: 'LK'),
    (Code: 752; Domain: $0037; Name: 'SE'),
    (Code: 756; Domain: $0037; Name: 'CH'),
    (Code: 760; Domain: $0003; Name: 'SY'),
    (Code: 158; Domain: $0050; Name: 'TW'),
    (Code: 834; Domain: $0052; Name: 'TZ'),
    (Code: 764; Domain: $003B; Name: 'TH'),
    (Code: 780; Domain: $003B; Name: 'TT'),
    (Code: 788; Domain: $0036; Name: 'TN'),
    (Code: 792; Domain: $0036; Name: 'TR'),
    (Code: 800; Domain: $003B; Name: 'UG'),
    (Code: 804; Domain: $003E; Name: 'UA'),
    (Code: 784; Domain: $0003; Name: 'AE'),
    (Code: 826; Domain: $0037; Name: 'GB'),
    (Code: 840; Domain: $003A; Name: 'US'),
    (Code: 841; Domain: $003A; Name: 'US'),
    (Code: 843; Domain: $003A; Name: 'US'),
    (Code: 842; Domain: $0012; Name: 'PS'),
    (Code: 858; Domain: $003B; Name: 'UY'),
    (Code: 860; Domain: $003A; Name: 'UZ'),
    (Code: 862; Domain: $0056; Name: 'VE'),
    (Code: 704; Domain: $0003; Name: 'VN'),
    (Code: 887; Domain: $0003; Name: 'YE'),
    (Code: 716; Domain: $0037; Name: 'ZW'));

implementation

end.
