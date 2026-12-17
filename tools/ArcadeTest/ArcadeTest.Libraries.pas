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
  ArcadeTest: what the games added to the libraries - frame pacing
  (Controls.FramePacing), key states (Controls.KeyStates), score tables
  (Configuration.ScoreTables) and synthesized sound effects
  (Audio.SoundEffects), with the games' own sounds rendered.
}
unit ArcadeTest.Libraries;

{$mode objfpc}
{$H+}

interface

procedure TestLibraries;

implementation

uses
  SysUtils,
  ArcadeTest.Checks,
  Controls.FramePacing,
  Controls.KeyStates,
  Configuration.ScoreTables,
  Audio.SoundEffects,
  Stackwell.SoundRecipes,
  Shardfield.SoundRecipes;

const
  Millisecond = 1000000;

procedure TestFramePacing;
var
  Pacer: TFramePacer;
  Now: QWord;
  Steps: LongInt;
  Total: LongInt;
  Tick: LongInt;
begin
  ResetFramePacer(Pacer, 60, 0);
  CheckNumber('nothing due at once', TakeDueSteps(Pacer, 0), 0);
  CheckNumber('a step after 17 ms', TakeDueSteps(Pacer, 17 * Millisecond), 1);
  CheckNumber('none again at 18 ms', TakeDueSteps(Pacer, 18 * Millisecond), 0);
  CheckNumber('the next is 16 ms off', MillisecondsToNextStep(Pacer, 18 * Millisecond), 16);
  { Ticks every 16 ms for a second: 60 steps, not 62. }
  ResetFramePacer(Pacer, 60, 0);
  Total := 0;
  Now := 0;
  for Tick := 1 to 62 do
  begin
    Now := Now + 16 * Millisecond;
    Total := Total + TakeDueSteps(Pacer, Now);
  end;
  CheckNumber('16 ms ticks for 992 ms: 59 steps', Total, 59);
  { A stall: at most MaximumSteps, then afresh. }
  ResetFramePacer(Pacer, 60, 0);
  Steps := TakeDueSteps(Pacer, 2000 * Millisecond);
  CheckNumber('a stall runs at most the most steps', Steps, DefaultMaximumSteps);
  CheckNumber('then counts afresh', TakeDueSteps(Pacer, 2010 * Millisecond), 0);
  CheckNumber('steps counted', Pacer.StepCount, DefaultMaximumSteps);
  CheckNear('a step is a sixtieth', StepSeconds(Pacer), 1 / 60, 1e-6);
end;

procedure TestKeyStates;
var
  Keys: TKeyStates;
begin
  Keys := TKeyStates.Create;
  try
    Check('a fresh press', Keys.Press($4B or $100));
    Check('a repeat is not fresh', not Keys.Press($4B or $100));
    Check('held', Keys.Held($4B or $100));
    Check('the press taken once', Keys.TakePress($4B or $100));
    Check('not twice', not Keys.TakePress($4B or $100));
    Keys.Release($4B or $100);
    Check('let go', not Keys.Held($4B or $100));
    { Tapped between frames: still seen. }
    Keys.Press($39);
    Keys.Release($39);
    Check('a tap is not held', not Keys.Held($39));
    Check('a tap is still a press', Keys.TakeAnyPress([$1E, $39]));
    Keys.Press($11);
    Keys.Press($1F);
    CheckNumber('two held', Keys.HeldCount, 2);
    Keys.ReleaseAll;
    Check('all let go', (Keys.HeldCount = 0) and not Keys.AnyHeld([$11, $1F]) and not Keys.TakePress($11));
    Check('out of range ignored', not Keys.Press(KeyStateCodes + 5));
  finally
    Keys.Free;
  end;
end;

procedure TestScoreTables;
var
  Table: TScoreTable;
  Entry: TScoreEntry;
  Texts: TStringArray;
  Index: LongInt;
  Sorted: Boolean;
begin
  ClearScoreTable(Table, 3);
  CheckNumber('an empty table takes a score', ScoreRank(Table, 10), 0);
  CheckNumber('but not nothing', ScoreRank(Table, 0), -1);
  InsertScore(Table, MakeScoreEntry(500, 2, 'Ann', '2026-12-01'));
  InsertScore(Table, MakeScoreEntry(900, 4, 'Bo', '2026-12-02'));
  InsertScore(Table, MakeScoreEntry(100, 1, 'Cy', '2026-12-03'));
  CheckText('highest first', Table.Entries[0].Name, 'Bo');
  CheckNumber('a full table refuses a lower score', ScoreRank(Table, 50), -1);
  CheckNumber('an equal score goes after', InsertScore(Table, MakeScoreEntry(500, 3, 'Di', '2026-12-04')), 2);
  CheckNumber('the table stays its size', Length(Table.Entries), 3);
  CheckText('the lowest fell off', Table.Entries[2].Name, 'Di');
  CheckText('encoded', EncodeScoreEntry(Table.Entries[0]), '900|4|2026-12-02|Bo');
  Check('a name with a bar reads back', DecodeScoreEntry('70|1|2026-01-01|A|B', Entry) and (Entry.Name = 'A|B'));
  Check('a bad score does not', not DecodeScoreEntry('x|1|2026-01-01|A', Entry));
  Check('a missing field does not', not DecodeScoreEntry('70|1', Entry));
  Texts := nil;
  SetLength(Texts, 5);
  Texts[0] := '10|1|d|low';
  Texts[1] := 'junk';
  Texts[2] := '30|2|d|high';
  Texts[3] := '20|1|d|mid';
  Texts[4] := '-5|1|d|bad';
  DecodeScoreTable(Texts, Table, 10);
  CheckNumber('unreadable entries left out', Length(Table.Entries), 3);
  Sorted := True;
  for Index := 1 to High(Table.Entries) do
    if Table.Entries[Index].Score > Table.Entries[Index - 1].Score then
      Sorted := False;
  Check('read back sorted', Sorted);
  CheckText('names cleaned', CleanScoreName('  Al'#9'ex  '), 'Alex');
  CheckNumber('names cut short', Length(CleanScoreName(StringOfChar('x', 40))), MaximumScoreNameLength);
  CheckText('a cut keeps whole characters', CleanScoreName(StringOfChar('x', 23) + #$C3#$A9#$C3#$A9),
    StringOfChar('x', 23) + #$C3#$A9);
end;

{ Zero crossings a second in the middle part of Samples. }
function MeasuredFrequency(const Samples: TSoundSamples; Rate: LongWord): Double;
var
  Index: LongInt;
  Crossings: LongInt;
  First: LongInt;
  Last: LongInt;
begin
  First := Length(Samples) div 4;
  Last := Length(Samples) * 3 div 4;
  Crossings := 0;
  for Index := First + 1 to Last do
    if (Samples[Index - 1] < 0) and (Samples[Index] >= 0) then
      Inc(Crossings);
  Result := Crossings / ((Last - First) / Rate);
end;

procedure TestSoundEffects;
var
  Recipe: TSoundRecipe;
  Samples: TSoundSamples;
  Again: TSoundSamples;
  Index: LongInt;
  Same: Boolean;
  Sound: TStackwellSound;
  Shard: TShardSound;
  Fine: Boolean;
begin
  Recipe := SoundRecipe(WaveSine, 440, 0);
  Recipe.Hold := 0.5;
  Recipe.Volume := 0.8;
  Samples := RenderSound(Recipe, SoundEffectRate);
  CheckNumber('half a second long', Length(Samples), SoundEffectRate div 2);
  CheckNear('a 440 Hz sine', MeasuredFrequency(Samples, SoundEffectRate), 440, 5);
  CheckNear('at its volume', SoundPeak(Samples), 0.8, 0.01);
  Recipe := SoundRecipe(WaveSquare, 1000, 0);
  Recipe.Hold := 0.2;
  Recipe.Delay := 0.1;
  Samples := RenderSound(Recipe, SoundEffectRate);
  CheckNumber('the delay counts in its length', Length(Samples), Round(0.3 * SoundEffectRate));
  CheckNear('silent while it waits', SoundPeak(Copy(Samples, 0, SoundEffectRate div 10 - 1)), 0, 1e-9);
  CheckNear('a 1000 Hz square', MeasuredFrequency(Copy(Samples, SoundEffectRate div 10, SoundEffectRate div 5),
    SoundEffectRate), 1000, 10);
  { A release fades to nothing. }
  Recipe := SoundRecipe(WaveTriangle, 300, 0.4);
  Samples := RenderSound(Recipe, SoundEffectRate);
  Check('a release fades out', Abs(Samples[High(Samples)]) < 0.01);
  { Noise is the same each time for a seed. }
  Recipe := SoundRecipe(WaveNoise, 4000, 0.1);
  Recipe.Seed := 77;
  Samples := RenderSound(Recipe, SoundEffectRate);
  Again := RenderSound(Recipe, SoundEffectRate);
  Same := Length(Samples) = Length(Again);
  for Index := 0 to High(Samples) do
    if Samples[Index] <> Again[Index] then
      Same := False;
  Check('noise repeats for its seed', Same);
  Check('noise is not silence', SoundPeak(Samples) > 0.2);
  { Mixed layers are clipped. }
  Recipe := SoundRecipe(WaveSquare, 200, 0);
  Recipe.Hold := 0.1;
  Recipe.Volume := 0.9;
  Samples := RenderSoundLayers([Recipe, Recipe]);
  CheckNear('mixed layers clipped', SoundPeak(Samples), 1, 1e-6);
  { The games' sounds all render, audibly and within range. }
  Fine := True;
  for Sound := Low(TStackwellSound) to High(TStackwellSound) do
  begin
    Samples := RenderSoundLayers(StackwellSoundLayers(Sound));
    if (Length(Samples) = 0) or (Length(Samples) > 3 * SoundEffectRate) or (SoundPeak(Samples) < 0.05) then
      Fine := False;
  end;
  Check('every Stackwell sound renders', Fine);
  Fine := True;
  for Shard := Low(TShardSound) to High(TShardSound) do
  begin
    Samples := RenderSoundLayers(ShardSoundLayers(Shard));
    if (Length(Samples) = 0) or (Length(Samples) > 3 * SoundEffectRate) or (SoundPeak(Samples) < 0.05) then
    begin
      WriteLn('[arcade] Shardfield sound ', Ord(Shard), ': ', Length(Samples), ' samples, peak ',
        SoundPeak(Samples):0:3);
      Fine := False;
    end;
  end;
  Check('every Shardfield sound renders', Fine);
end;

procedure TestLibraries;
begin
  TestFramePacing;
  TestKeyStates;
  TestScoreTables;
  TestSoundEffects;
end;

end.
