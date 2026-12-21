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
  How many columns of a character-cell terminal a character takes: 2 for
  the wide East Asian characters (CJK ideographs, kana, Hangul
  syllables, full-width forms, most emoji), 0 for combining marks and
  the other characters that take no room of their own (zero-width
  spaces and joiners, bidirectional marks), 1 for the rest. The ranges
  are those of the C library's wcwidth (mlibc's, from the Unicode
  Character Database's EastAsianWidth and general categories), so the
  system's terminals - the kernel's framebuffer console and the terminal
  window - put text where curses programs (nano, vim) expect it.
  Self-contained (no heap), used by the kernel and by userland.
}
unit CharacterColumns;

{$mode objfpc}

interface

{ 0, 1 or 2; control characters are the caller's business (1). }
function ColumnsOfCharacter(CodePoint: LongWord): LongInt;

implementation

type
  TCodePointRange = record
    First: LongWord;
    Last: LongWord;
  end;

const
  ZeroWidthRanges: array[0..326] of TCodePointRange = (
    (First: $00300; Last: $0036F), (First: $00483; Last: $00489), (First: $00591; Last: $005BD),
    (First: $005BF; Last: $005BF), (First: $005C1; Last: $005C2), (First: $005C4; Last: $005C5),
    (First: $005C7; Last: $005C7), (First: $00610; Last: $0061A), (First: $0064B; Last: $0065F),
    (First: $00670; Last: $00670), (First: $006D6; Last: $006DC), (First: $006DF; Last: $006E4),
    (First: $006E7; Last: $006E8), (First: $006EA; Last: $006ED), (First: $00711; Last: $00711),
    (First: $00730; Last: $0074A), (First: $007A6; Last: $007B0), (First: $007EB; Last: $007F3),
    (First: $007FD; Last: $007FD), (First: $00816; Last: $00819), (First: $0081B; Last: $00823),
    (First: $00825; Last: $00827), (First: $00829; Last: $0082D), (First: $00859; Last: $0085B),
    (First: $008D3; Last: $008E1), (First: $008E3; Last: $00902), (First: $0093A; Last: $0093A),
    (First: $0093C; Last: $0093C), (First: $00941; Last: $00948), (First: $0094D; Last: $0094D),
    (First: $00951; Last: $00957), (First: $00962; Last: $00963), (First: $00981; Last: $00981),
    (First: $009BC; Last: $009BC), (First: $009C1; Last: $009C4), (First: $009CD; Last: $009CD),
    (First: $009E2; Last: $009E3), (First: $009FE; Last: $009FE), (First: $00A01; Last: $00A02),
    (First: $00A3C; Last: $00A3C), (First: $00A41; Last: $00A42), (First: $00A47; Last: $00A48),
    (First: $00A4B; Last: $00A4D), (First: $00A51; Last: $00A51), (First: $00A70; Last: $00A71),
    (First: $00A75; Last: $00A75), (First: $00A81; Last: $00A82), (First: $00ABC; Last: $00ABC),
    (First: $00AC1; Last: $00AC5), (First: $00AC7; Last: $00AC8), (First: $00ACD; Last: $00ACD),
    (First: $00AE2; Last: $00AE3), (First: $00AFA; Last: $00AFF), (First: $00B01; Last: $00B01),
    (First: $00B3C; Last: $00B3C), (First: $00B3F; Last: $00B3F), (First: $00B41; Last: $00B44),
    (First: $00B4D; Last: $00B4D), (First: $00B55; Last: $00B56), (First: $00B62; Last: $00B63),
    (First: $00B82; Last: $00B82), (First: $00BC0; Last: $00BC0), (First: $00BCD; Last: $00BCD),
    (First: $00C00; Last: $00C00), (First: $00C04; Last: $00C04), (First: $00C3E; Last: $00C40),
    (First: $00C46; Last: $00C48), (First: $00C4A; Last: $00C4D), (First: $00C55; Last: $00C56),
    (First: $00C62; Last: $00C63), (First: $00C81; Last: $00C81), (First: $00CBC; Last: $00CBC),
    (First: $00CBF; Last: $00CBF), (First: $00CC6; Last: $00CC6), (First: $00CCC; Last: $00CCD),
    (First: $00CE2; Last: $00CE3), (First: $00D00; Last: $00D01), (First: $00D3B; Last: $00D3C),
    (First: $00D41; Last: $00D44), (First: $00D4D; Last: $00D4D), (First: $00D62; Last: $00D63),
    (First: $00D81; Last: $00D81), (First: $00DCA; Last: $00DCA), (First: $00DD2; Last: $00DD4),
    (First: $00DD6; Last: $00DD6), (First: $00E31; Last: $00E31), (First: $00E34; Last: $00E3A),
    (First: $00E47; Last: $00E4E), (First: $00EB1; Last: $00EB1), (First: $00EB4; Last: $00EBC),
    (First: $00EC8; Last: $00ECD), (First: $00F18; Last: $00F19), (First: $00F35; Last: $00F35),
    (First: $00F37; Last: $00F37), (First: $00F39; Last: $00F39), (First: $00F71; Last: $00F7E),
    (First: $00F80; Last: $00F84), (First: $00F86; Last: $00F87), (First: $00F8D; Last: $00F97),
    (First: $00F99; Last: $00FBC), (First: $00FC6; Last: $00FC6), (First: $0102D; Last: $01030),
    (First: $01032; Last: $01037), (First: $01039; Last: $0103A), (First: $0103D; Last: $0103E),
    (First: $01058; Last: $01059), (First: $0105E; Last: $01060), (First: $01071; Last: $01074),
    (First: $01082; Last: $01082), (First: $01085; Last: $01086), (First: $0108D; Last: $0108D),
    (First: $0109D; Last: $0109D), (First: $0135D; Last: $0135F), (First: $01712; Last: $01714),
    (First: $01732; Last: $01734), (First: $01752; Last: $01753), (First: $01772; Last: $01773),
    (First: $017B4; Last: $017B5), (First: $017B7; Last: $017BD), (First: $017C6; Last: $017C6),
    (First: $017C9; Last: $017D3), (First: $017DD; Last: $017DD), (First: $0180B; Last: $0180D),
    (First: $01885; Last: $01886), (First: $018A9; Last: $018A9), (First: $01920; Last: $01922),
    (First: $01927; Last: $01928), (First: $01932; Last: $01932), (First: $01939; Last: $0193B),
    (First: $01A17; Last: $01A18), (First: $01A1B; Last: $01A1B), (First: $01A56; Last: $01A56),
    (First: $01A58; Last: $01A5E), (First: $01A60; Last: $01A60), (First: $01A62; Last: $01A62),
    (First: $01A65; Last: $01A6C), (First: $01A73; Last: $01A7C), (First: $01A7F; Last: $01A7F),
    (First: $01AB0; Last: $01AC0), (First: $01B00; Last: $01B03), (First: $01B34; Last: $01B34),
    (First: $01B36; Last: $01B3A), (First: $01B3C; Last: $01B3C), (First: $01B42; Last: $01B42),
    (First: $01B6B; Last: $01B73), (First: $01B80; Last: $01B81), (First: $01BA2; Last: $01BA5),
    (First: $01BA8; Last: $01BA9), (First: $01BAB; Last: $01BAD), (First: $01BE6; Last: $01BE6),
    (First: $01BE8; Last: $01BE9), (First: $01BED; Last: $01BED), (First: $01BEF; Last: $01BF1),
    (First: $01C2C; Last: $01C33), (First: $01C36; Last: $01C37), (First: $01CD0; Last: $01CD2),
    (First: $01CD4; Last: $01CE0), (First: $01CE2; Last: $01CE8), (First: $01CED; Last: $01CED),
    (First: $01CF4; Last: $01CF4), (First: $01CF8; Last: $01CF9), (First: $01DC0; Last: $01DF9),
    (First: $01DFB; Last: $01DFF), (First: $0200B; Last: $0200F), (First: $02028; Last: $0202E),
    (First: $02060; Last: $02063), (First: $020D0; Last: $020F0), (First: $02CEF; Last: $02CF1),
    (First: $02D7F; Last: $02D7F), (First: $02DE0; Last: $02DFF), (First: $0302A; Last: $0302D),
    (First: $03099; Last: $0309A), (First: $0A66F; Last: $0A672), (First: $0A674; Last: $0A67D),
    (First: $0A69E; Last: $0A69F), (First: $0A6F0; Last: $0A6F1), (First: $0A802; Last: $0A802),
    (First: $0A806; Last: $0A806), (First: $0A80B; Last: $0A80B), (First: $0A825; Last: $0A826),
    (First: $0A82C; Last: $0A82C), (First: $0A8C4; Last: $0A8C5), (First: $0A8E0; Last: $0A8F1),
    (First: $0A8FF; Last: $0A8FF), (First: $0A926; Last: $0A92D), (First: $0A947; Last: $0A951),
    (First: $0A980; Last: $0A982), (First: $0A9B3; Last: $0A9B3), (First: $0A9B6; Last: $0A9B9),
    (First: $0A9BC; Last: $0A9BD), (First: $0A9E5; Last: $0A9E5), (First: $0AA29; Last: $0AA2E),
    (First: $0AA31; Last: $0AA32), (First: $0AA35; Last: $0AA36), (First: $0AA43; Last: $0AA43),
    (First: $0AA4C; Last: $0AA4C), (First: $0AA7C; Last: $0AA7C), (First: $0AAB0; Last: $0AAB0),
    (First: $0AAB2; Last: $0AAB4), (First: $0AAB7; Last: $0AAB8), (First: $0AABE; Last: $0AABF),
    (First: $0AAC1; Last: $0AAC1), (First: $0AAEC; Last: $0AAED), (First: $0AAF6; Last: $0AAF6),
    (First: $0ABE5; Last: $0ABE5), (First: $0ABE8; Last: $0ABE8), (First: $0ABED; Last: $0ABED),
    (First: $0FB1E; Last: $0FB1E), (First: $0FE00; Last: $0FE0F), (First: $0FE20; Last: $0FE2F),
    (First: $101FD; Last: $101FD), (First: $102E0; Last: $102E0), (First: $10376; Last: $1037A),
    (First: $10A01; Last: $10A03), (First: $10A05; Last: $10A06), (First: $10A0C; Last: $10A0F),
    (First: $10A38; Last: $10A3A), (First: $10A3F; Last: $10A3F), (First: $10AE5; Last: $10AE6),
    (First: $10D24; Last: $10D27), (First: $10EAB; Last: $10EAC), (First: $10F46; Last: $10F50),
    (First: $11001; Last: $11001), (First: $11038; Last: $11046), (First: $1107F; Last: $11081),
    (First: $110B3; Last: $110B6), (First: $110B9; Last: $110BA), (First: $11100; Last: $11102),
    (First: $11127; Last: $1112B), (First: $1112D; Last: $11134), (First: $11173; Last: $11173),
    (First: $11180; Last: $11181), (First: $111B6; Last: $111BE), (First: $111C9; Last: $111CC),
    (First: $111CF; Last: $111CF), (First: $1122F; Last: $11231), (First: $11234; Last: $11234),
    (First: $11236; Last: $11237), (First: $1123E; Last: $1123E), (First: $112DF; Last: $112DF),
    (First: $112E3; Last: $112EA), (First: $11300; Last: $11301), (First: $1133B; Last: $1133C),
    (First: $11340; Last: $11340), (First: $11366; Last: $1136C), (First: $11370; Last: $11374),
    (First: $11438; Last: $1143F), (First: $11442; Last: $11444), (First: $11446; Last: $11446),
    (First: $1145E; Last: $1145E), (First: $114B3; Last: $114B8), (First: $114BA; Last: $114BA),
    (First: $114BF; Last: $114C0), (First: $114C2; Last: $114C3), (First: $115B2; Last: $115B5),
    (First: $115BC; Last: $115BD), (First: $115BF; Last: $115C0), (First: $115DC; Last: $115DD),
    (First: $11633; Last: $1163A), (First: $1163D; Last: $1163D), (First: $1163F; Last: $11640),
    (First: $116AB; Last: $116AB), (First: $116AD; Last: $116AD), (First: $116B0; Last: $116B5),
    (First: $116B7; Last: $116B7), (First: $1171D; Last: $1171F), (First: $11722; Last: $11725),
    (First: $11727; Last: $1172B), (First: $1182F; Last: $11837), (First: $11839; Last: $1183A),
    (First: $1193B; Last: $1193C), (First: $1193E; Last: $1193E), (First: $11943; Last: $11943),
    (First: $119D4; Last: $119D7), (First: $119DA; Last: $119DB), (First: $119E0; Last: $119E0),
    (First: $11A01; Last: $11A0A), (First: $11A33; Last: $11A38), (First: $11A3B; Last: $11A3E),
    (First: $11A47; Last: $11A47), (First: $11A51; Last: $11A56), (First: $11A59; Last: $11A5B),
    (First: $11A8A; Last: $11A96), (First: $11A98; Last: $11A99), (First: $11C30; Last: $11C36),
    (First: $11C38; Last: $11C3D), (First: $11C3F; Last: $11C3F), (First: $11C92; Last: $11CA7),
    (First: $11CAA; Last: $11CB0), (First: $11CB2; Last: $11CB3), (First: $11CB5; Last: $11CB6),
    (First: $11D31; Last: $11D36), (First: $11D3A; Last: $11D3A), (First: $11D3C; Last: $11D3D),
    (First: $11D3F; Last: $11D45), (First: $11D47; Last: $11D47), (First: $11D90; Last: $11D91),
    (First: $11D95; Last: $11D95), (First: $11D97; Last: $11D97), (First: $11EF3; Last: $11EF4),
    (First: $16AF0; Last: $16AF4), (First: $16B30; Last: $16B36), (First: $16F4F; Last: $16F4F),
    (First: $16F8F; Last: $16F92), (First: $16FE4; Last: $16FE4), (First: $1BC9D; Last: $1BC9E),
    (First: $1D167; Last: $1D169), (First: $1D17B; Last: $1D182), (First: $1D185; Last: $1D18B),
    (First: $1D1AA; Last: $1D1AD), (First: $1D242; Last: $1D244), (First: $1DA00; Last: $1DA36),
    (First: $1DA3B; Last: $1DA6C), (First: $1DA75; Last: $1DA75), (First: $1DA84; Last: $1DA84),
    (First: $1DA9B; Last: $1DA9F), (First: $1DAA1; Last: $1DAAF), (First: $1E000; Last: $1E006),
    (First: $1E008; Last: $1E018), (First: $1E01B; Last: $1E021), (First: $1E023; Last: $1E024),
    (First: $1E026; Last: $1E02A), (First: $1E130; Last: $1E136), (First: $1E2EC; Last: $1E2EF),
    (First: $1E8D0; Last: $1E8D6), (First: $1E944; Last: $1E94A), (First: $E0100; Last: $E01EF));

  WideRanges: array[0..115] of TCodePointRange = (
    (First: $01100; Last: $0115F), (First: $0231A; Last: $0231B), (First: $02329; Last: $0232A),
    (First: $023E9; Last: $023EC), (First: $023F0; Last: $023F0), (First: $023F3; Last: $023F3),
    (First: $025FD; Last: $025FE), (First: $02614; Last: $02615), (First: $02648; Last: $02653),
    (First: $0267F; Last: $0267F), (First: $02693; Last: $02693), (First: $026A1; Last: $026A1),
    (First: $026AA; Last: $026AB), (First: $026BD; Last: $026BE), (First: $026C4; Last: $026C5),
    (First: $026CE; Last: $026CE), (First: $026D4; Last: $026D4), (First: $026EA; Last: $026EA),
    (First: $026F2; Last: $026F3), (First: $026F5; Last: $026F5), (First: $026FA; Last: $026FA),
    (First: $026FD; Last: $026FD), (First: $02705; Last: $02705), (First: $0270A; Last: $0270B),
    (First: $02728; Last: $02728), (First: $0274C; Last: $0274C), (First: $0274E; Last: $0274E),
    (First: $02753; Last: $02755), (First: $02757; Last: $02757), (First: $02795; Last: $02797),
    (First: $027B0; Last: $027B0), (First: $027BF; Last: $027BF), (First: $02B1B; Last: $02B1C),
    (First: $02B50; Last: $02B50), (First: $02B55; Last: $02B55), (First: $02E80; Last: $02E99),
    (First: $02E9B; Last: $02EF3), (First: $02F00; Last: $02FD5), (First: $02FF0; Last: $02FFB),
    (First: $03000; Last: $0303E), (First: $03041; Last: $03096), (First: $03099; Last: $030FF),
    (First: $03105; Last: $0312F), (First: $03131; Last: $0318E), (First: $03190; Last: $031E3),
    (First: $031F0; Last: $0321E), (First: $03220; Last: $03247), (First: $03250; Last: $04DBF),
    (First: $04E00; Last: $0A48C), (First: $0A490; Last: $0A4C6), (First: $0A960; Last: $0A97C),
    (First: $0AC00; Last: $0D7A3), (First: $0F900; Last: $0FAFF), (First: $0FE10; Last: $0FE19),
    (First: $0FE30; Last: $0FE52), (First: $0FE54; Last: $0FE66), (First: $0FE68; Last: $0FE6B),
    (First: $0FF01; Last: $0FF60), (First: $0FFE0; Last: $0FFE6), (First: $16FE0; Last: $16FE4),
    (First: $16FF0; Last: $16FF1), (First: $17000; Last: $187F7), (First: $18800; Last: $18CD5),
    (First: $18D00; Last: $18D08), (First: $1B000; Last: $1B11E), (First: $1B150; Last: $1B152),
    (First: $1B164; Last: $1B167), (First: $1B170; Last: $1B2FB), (First: $1F004; Last: $1F004),
    (First: $1F0CF; Last: $1F0CF), (First: $1F18E; Last: $1F18E), (First: $1F191; Last: $1F19A),
    (First: $1F200; Last: $1F202), (First: $1F210; Last: $1F23B), (First: $1F240; Last: $1F248),
    (First: $1F250; Last: $1F251), (First: $1F260; Last: $1F265), (First: $1F300; Last: $1F320),
    (First: $1F32D; Last: $1F335), (First: $1F337; Last: $1F37C), (First: $1F37E; Last: $1F393),
    (First: $1F3A0; Last: $1F3CA), (First: $1F3CF; Last: $1F3D3), (First: $1F3E0; Last: $1F3F0),
    (First: $1F3F4; Last: $1F3F4), (First: $1F3F8; Last: $1F43E), (First: $1F440; Last: $1F440),
    (First: $1F442; Last: $1F4FC), (First: $1F4FF; Last: $1F53D), (First: $1F54B; Last: $1F54E),
    (First: $1F550; Last: $1F567), (First: $1F57A; Last: $1F57A), (First: $1F595; Last: $1F596),
    (First: $1F5A4; Last: $1F5A4), (First: $1F5FB; Last: $1F64F), (First: $1F680; Last: $1F6C5),
    (First: $1F6CC; Last: $1F6CC), (First: $1F6D0; Last: $1F6D2), (First: $1F6D5; Last: $1F6D7),
    (First: $1F6EB; Last: $1F6EC), (First: $1F6F4; Last: $1F6FC), (First: $1F7E0; Last: $1F7EB),
    (First: $1F90C; Last: $1F93A), (First: $1F93C; Last: $1F945), (First: $1F947; Last: $1F978),
    (First: $1F97A; Last: $1F9CB), (First: $1F9CD; Last: $1F9FF), (First: $1FA70; Last: $1FA74),
    (First: $1FA78; Last: $1FA7A), (First: $1FA80; Last: $1FA86), (First: $1FA90; Last: $1FAA8),
    (First: $1FAB0; Last: $1FAB6), (First: $1FAC0; Last: $1FAC2), (First: $1FAD0; Last: $1FAD6),
    (First: $20000; Last: $2FFFD), (First: $30000; Last: $3FFFD));

{ True if CodePoint is in one of Ranges (sorted, apart). }
function InRanges(CodePoint: LongWord; const Ranges: array of TCodePointRange): Boolean;
var
  Low, High, Middle: LongInt;
begin
  Low := 0;
  High := Length(Ranges) - 1;
  if (High < 0) or (CodePoint < Ranges[0].First) or (CodePoint > Ranges[High].Last) then
    Exit(False);
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if CodePoint < Ranges[Middle].First then
      High := Middle - 1
    else if CodePoint > Ranges[Middle].Last then
      Low := Middle + 1
    else
      Exit(True);
  end;
  Result := False;
end;

function ColumnsOfCharacter(CodePoint: LongWord): LongInt;
begin
  if CodePoint < $300 then
    Exit(1);
  if InRanges(CodePoint, ZeroWidthRanges) then
    Result := 0
  else if InRanges(CodePoint, WideRanges) then
    Result := 2
  else
    Result := 1;
end;

end.
