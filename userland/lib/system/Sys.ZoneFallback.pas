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
  The time zone database's built-in stand-in, for a system without
  /usr/share/zoneinfo/tzdata.zi: the zones people use most, with the
  daylight saving rules in force today applied to every year since 1970
  (the European Union's and the UK's, the United States' and Canada's,
  south-eastern Australia's and New Zealand's), in tzdata.zi's own
  form so the same code reads it. Places whose rules change often are
  left out rather than shown wrong.
}
unit Sys.ZoneFallback;

{$mode objfpc}{$H+}

interface

const
  FallbackZoneSource: PChar =
    'R EU 1970 ma - Mar lastSu 1u 1 S'#10 +
    'R EU 1970 ma - O lastSu 1u 0 -'#10 +
    'R US 1970 ma - Mar Su>=8 2 1 D'#10 +
    'R US 1970 ma - N Su>=1 2 0 S'#10 +
    'R AN 1970 ma - Ap Su>=1 2s 0 S'#10 +
    'R AN 1970 ma - O Su>=1 2s 1 D'#10 +
    'R NZ 1970 ma - Ap Su>=1 2s 0 S'#10 +
    'R NZ 1970 ma - S lastSu 2s 1 D'#10 +
    'Z Pacific/Honolulu -10 - HST'#10 +
    'Z America/Anchorage -9 US AKST/AKDT'#10 +
    'Z America/Los_Angeles -8 US PST/PDT'#10 +
    'Z America/Vancouver -8 US PST/PDT'#10 +
    'Z America/Denver -7 US MST/MDT'#10 +
    'Z America/Edmonton -7 US MST/MDT'#10 +
    'Z America/Phoenix -7 - MST'#10 +
    'Z America/Chicago -6 US CST/CDT'#10 +
    'Z America/Winnipeg -6 US CST/CDT'#10 +
    'Z America/Mexico_City -6 - CST'#10 +
    'Z America/New_York -5 US EST/EDT'#10 +
    'Z America/Toronto -5 US EST/EDT'#10 +
    'Z America/Bogota -5 - %z'#10 +
    'Z America/Lima -5 - %z'#10 +
    'Z America/Halifax -4 US AST/ADT'#10 +
    'Z America/Caracas -4 - %z'#10 +
    'Z America/St_Johns -3:30 US NST/NDT'#10 +
    'Z America/Sao_Paulo -3 - %z'#10 +
    'Z America/Argentina/Buenos_Aires -3 - %z'#10 +
    'Z Atlantic/Reykjavik 0 - GMT'#10 +
    'Z Etc/UTC 0 - UTC'#10 +
    'Z Europe/London 0 EU GMT/BST'#10 +
    'Z Europe/Dublin 0 EU GMT/IST'#10 +
    'Z Europe/Lisbon 0 EU WET/WEST'#10 +
    'Z Africa/Lagos 1 - WAT'#10 +
    'Z Europe/Amsterdam 1 EU CET/CEST'#10 +
    'Z Europe/Berlin 1 EU CET/CEST'#10 +
    'Z Europe/Brussels 1 EU CET/CEST'#10 +
    'Z Europe/Budapest 1 EU CET/CEST'#10 +
    'Z Europe/Copenhagen 1 EU CET/CEST'#10 +
    'Z Europe/Madrid 1 EU CET/CEST'#10 +
    'Z Europe/Oslo 1 EU CET/CEST'#10 +
    'Z Europe/Paris 1 EU CET/CEST'#10 +
    'Z Europe/Prague 1 EU CET/CEST'#10 +
    'Z Europe/Rome 1 EU CET/CEST'#10 +
    'Z Europe/Stockholm 1 EU CET/CEST'#10 +
    'Z Europe/Vienna 1 EU CET/CEST'#10 +
    'Z Europe/Warsaw 1 EU CET/CEST'#10 +
    'Z Europe/Zurich 1 EU CET/CEST'#10 +
    'Z Africa/Johannesburg 2 - SAST'#10 +
    'Z Europe/Athens 2 EU EET/EEST'#10 +
    'Z Europe/Bucharest 2 EU EET/EEST'#10 +
    'Z Europe/Helsinki 2 EU EET/EEST'#10 +
    'Z Europe/Kyiv 2 EU EET/EEST'#10 +
    'Z Africa/Nairobi 3 - EAT'#10 +
    'Z Asia/Riyadh 3 - %z'#10 +
    'Z Europe/Istanbul 3 - %z'#10 +
    'Z Europe/Moscow 3 - MSK'#10 +
    'Z Asia/Dubai 4 - %z'#10 +
    'Z Asia/Karachi 5 - PKT'#10 +
    'Z Asia/Kolkata 5:30 - IST'#10 +
    'Z Asia/Kathmandu 5:45 - %z'#10 +
    'Z Asia/Dhaka 6 - %z'#10 +
    'Z Asia/Bangkok 7 - %z'#10 +
    'Z Asia/Jakarta 7 - WIB'#10 +
    'Z Asia/Hong_Kong 8 - HKT'#10 +
    'Z Asia/Shanghai 8 - CST'#10 +
    'Z Asia/Singapore 8 - %z'#10 +
    'Z Australia/Perth 8 - AWST'#10 +
    'Z Asia/Seoul 9 - KST'#10 +
    'Z Asia/Tokyo 9 - JST'#10 +
    'Z Australia/Adelaide 9:30 AN ACST/ACDT'#10 +
    'Z Australia/Brisbane 10 - AEST'#10 +
    'Z Australia/Melbourne 10 AN AEST/AEDT'#10 +
    'Z Australia/Sydney 10 AN AEST/AEDT'#10 +
    'Z Pacific/Auckland 12 NZ NZST/NZDT'#10 +
    'L Etc/UTC UTC'#10;

  { The zones offered to choose from, as zone.tab would list them. }
  FallbackZoneTable: PChar =
    'XX +0000+00000 Pacific/Honolulu'#10 +
    'XX +0000+00000 America/Anchorage'#10 +
    'XX +0000+00000 America/Los_Angeles'#10 +
    'XX +0000+00000 America/Vancouver'#10 +
    'XX +0000+00000 America/Denver'#10 +
    'XX +0000+00000 America/Edmonton'#10 +
    'XX +0000+00000 America/Phoenix'#10 +
    'XX +0000+00000 America/Chicago'#10 +
    'XX +0000+00000 America/Winnipeg'#10 +
    'XX +0000+00000 America/Mexico_City'#10 +
    'XX +0000+00000 America/New_York'#10 +
    'XX +0000+00000 America/Toronto'#10 +
    'XX +0000+00000 America/Bogota'#10 +
    'XX +0000+00000 America/Lima'#10 +
    'XX +0000+00000 America/Halifax'#10 +
    'XX +0000+00000 America/Caracas'#10 +
    'XX +0000+00000 America/St_Johns'#10 +
    'XX +0000+00000 America/Sao_Paulo'#10 +
    'XX +0000+00000 America/Argentina/Buenos_Aires'#10 +
    'XX +0000+00000 Atlantic/Reykjavik'#10 +
    'XX +0000+00000 UTC'#10 +
    'XX +0000+00000 Europe/London'#10 +
    'XX +0000+00000 Europe/Dublin'#10 +
    'XX +0000+00000 Europe/Lisbon'#10 +
    'XX +0000+00000 Africa/Lagos'#10 +
    'XX +0000+00000 Europe/Amsterdam'#10 +
    'XX +0000+00000 Europe/Berlin'#10 +
    'XX +0000+00000 Europe/Brussels'#10 +
    'XX +0000+00000 Europe/Budapest'#10 +
    'XX +0000+00000 Europe/Copenhagen'#10 +
    'XX +0000+00000 Europe/Madrid'#10 +
    'XX +0000+00000 Europe/Oslo'#10 +
    'XX +0000+00000 Europe/Paris'#10 +
    'XX +0000+00000 Europe/Prague'#10 +
    'XX +0000+00000 Europe/Rome'#10 +
    'XX +0000+00000 Europe/Stockholm'#10 +
    'XX +0000+00000 Europe/Vienna'#10 +
    'XX +0000+00000 Europe/Warsaw'#10 +
    'XX +0000+00000 Europe/Zurich'#10 +
    'XX +0000+00000 Africa/Johannesburg'#10 +
    'XX +0000+00000 Europe/Athens'#10 +
    'XX +0000+00000 Europe/Bucharest'#10 +
    'XX +0000+00000 Europe/Helsinki'#10 +
    'XX +0000+00000 Europe/Kyiv'#10 +
    'XX +0000+00000 Africa/Nairobi'#10 +
    'XX +0000+00000 Asia/Riyadh'#10 +
    'XX +0000+00000 Europe/Istanbul'#10 +
    'XX +0000+00000 Europe/Moscow'#10 +
    'XX +0000+00000 Asia/Dubai'#10 +
    'XX +0000+00000 Asia/Karachi'#10 +
    'XX +0000+00000 Asia/Kolkata'#10 +
    'XX +0000+00000 Asia/Kathmandu'#10 +
    'XX +0000+00000 Asia/Dhaka'#10 +
    'XX +0000+00000 Asia/Bangkok'#10 +
    'XX +0000+00000 Asia/Jakarta'#10 +
    'XX +0000+00000 Asia/Hong_Kong'#10 +
    'XX +0000+00000 Asia/Shanghai'#10 +
    'XX +0000+00000 Asia/Singapore'#10 +
    'XX +0000+00000 Australia/Perth'#10 +
    'XX +0000+00000 Asia/Seoul'#10 +
    'XX +0000+00000 Asia/Tokyo'#10 +
    'XX +0000+00000 Australia/Adelaide'#10 +
    'XX +0000+00000 Australia/Brisbane'#10 +
    'XX +0000+00000 Australia/Melbourne'#10 +
    'XX +0000+00000 Australia/Sydney'#10 +
    'XX +0000+00000 Pacific/Auckland'#10;

implementation

end.
