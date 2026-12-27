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
  Which Intel family 6 models have idle state tables of their own and
  what goes with each, as Linux's intel_idle lists them (intel_idle_ids
  and its idle_cpu records): the table, the auto-demotion enables to
  clear, whether C1E promotion is turned off, whether the table is
  checked against the firmware's _CST, and the start-up update the
  model's table gets. A model not listed takes the firmware's _CST
  states (or none). Tremont (Elkhart Lake, Jasper Lake) is listed
  without a table: _CST gives its states, and C1E promotion is turned
  off once it does.
}
unit Kernel.Arch.IntelIdleModels;

{$mode objfpc}

interface

uses
  Kernel.Arch.IntelIdleDefinitions;

{ The family 6 model's entry, or nil if intel_idle has none. }
function FindIntelIdleModel(Family, Model: LongWord): PIntelIdleModel;

implementation

uses
  Kernel.Arch.IntelIdleClientTables,
  Kernel.Arch.IntelIdleAtomTables,
  Kernel.Arch.IntelIdleServerTables;

const
  NehalemAutoDemotion = NehalemC1AutoDemotion or NehalemC3AutoDemotion;

  NehalemProcessor: TIntelIdleProcessor = (Entries: @NehalemStates[0]; Count: Length(NehalemStates);
    AutoDemotionBits: NehalemAutoDemotion; Attributes: IntelIdleNoC1EPromotion);
  NehalemServerProcessor: TIntelIdleProcessor = (Entries: @NehalemStates[0]; Count: Length(NehalemStates);
    AutoDemotionBits: NehalemAutoDemotion; Attributes: IntelIdleNoC1EPromotion or IntelIdleChecksFirmware);
  BonnellProcessor: TIntelIdleProcessor = (Entries: @BonnellStates[0]; Count: Length(BonnellStates);
    AutoDemotionBits: 0; Attributes: 0);
  TangierProcessor: TIntelIdleProcessor = (Entries: @TangierStates[0]; Count: Length(TangierStates);
    AutoDemotionBits: 0; Attributes: 0);
  LincroftProcessor: TIntelIdleProcessor = (Entries: @BonnellStates[0]; Count: Length(BonnellStates);
    AutoDemotionBits: LincroftC6AutoDemotion; Attributes: 0);
  SandyBridgeProcessor: TIntelIdleProcessor = (Entries: @SandyBridgeStates[0]; Count: Length(SandyBridgeStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion);
  SandyBridgeServerProcessor: TIntelIdleProcessor = (Entries: @SandyBridgeStates[0];
    Count: Length(SandyBridgeStates); AutoDemotionBits: 0;
    Attributes: IntelIdleNoC1EPromotion or IntelIdleChecksFirmware);
  BayTrailProcessor: TIntelIdleProcessor = (Entries: @BayTrailStates[0]; Count: Length(BayTrailStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion);
  CherryTrailProcessor: TIntelIdleProcessor = (Entries: @CherryTrailStates[0]; Count: Length(CherryTrailStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion);
  IvyBridgeProcessor: TIntelIdleProcessor = (Entries: @IvyBridgeStates[0]; Count: Length(IvyBridgeStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion);
  IvyTownProcessor: TIntelIdleProcessor = (Entries: @IvyTownStates[0]; Count: Length(IvyTownStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion or IntelIdleChecksFirmware);
  HaswellProcessor: TIntelIdleProcessor = (Entries: @HaswellStates[0]; Count: Length(HaswellStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion);
  HaswellServerProcessor: TIntelIdleProcessor = (Entries: @HaswellStates[0]; Count: Length(HaswellStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion or IntelIdleChecksFirmware);
  BroadwellProcessor: TIntelIdleProcessor = (Entries: @BroadwellStates[0]; Count: Length(BroadwellStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion);
  BroadwellServerProcessor: TIntelIdleProcessor = (Entries: @BroadwellStates[0]; Count: Length(BroadwellStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion or IntelIdleChecksFirmware);
  SkylakeProcessor: TIntelIdleProcessor = (Entries: @SkylakeStates[0]; Count: Length(SkylakeStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion);
  SkylakeServerProcessor: TIntelIdleProcessor = (Entries: @SkylakeServerStates[0];
    Count: Length(SkylakeServerStates); AutoDemotionBits: 0;
    Attributes: IntelIdleNoC1EPromotion or IntelIdleChecksFirmware);
  IceLakeServerProcessor: TIntelIdleProcessor = (Entries: @IceLakeServerStates[0];
    Count: Length(IceLakeServerStates); AutoDemotionBits: 0;
    Attributes: IntelIdleNoC1EPromotion or IntelIdleChecksFirmware);
  AlderLakeProcessor: TIntelIdleProcessor = (Entries: @AlderLakeStates[0]; Count: Length(AlderLakeStates);
    AutoDemotionBits: 0; Attributes: 0);
  AlderLakeMobileProcessor: TIntelIdleProcessor = (Entries: @AlderLakeMobileStates[0];
    Count: Length(AlderLakeMobileStates); AutoDemotionBits: 0; Attributes: 0);
  MeteorLakeMobileProcessor: TIntelIdleProcessor = (Entries: @MeteorLakeMobileStates[0];
    Count: Length(MeteorLakeMobileStates); AutoDemotionBits: 0; Attributes: 0);
  PantherLakeProcessor: TIntelIdleProcessor = (Entries: @PantherLakeStates[0]; Count: Length(PantherLakeStates);
    AutoDemotionBits: 0; Attributes: 0);
  GracemontProcessor: TIntelIdleProcessor = (Entries: @GracemontStates[0]; Count: Length(GracemontStates);
    AutoDemotionBits: 0; Attributes: 0);
  SapphireRapidsProcessor: TIntelIdleProcessor = (Entries: @SapphireRapidsStates[0];
    Count: Length(SapphireRapidsStates); AutoDemotionBits: 0;
    Attributes: IntelIdleNoC1EPromotion or IntelIdleC1Demotion or IntelIdleChecksFirmware);
  GraniteRapidsProcessor: TIntelIdleProcessor = (Entries: @GraniteRapidsStates[0];
    Count: Length(GraniteRapidsStates); AutoDemotionBits: 0;
    Attributes: IntelIdleNoC1EPromotion or IntelIdleC1Demotion or IntelIdleChecksFirmware);
  GraniteRapidsDProcessor: TIntelIdleProcessor = (Entries: @GraniteRapidsDStates[0];
    Count: Length(GraniteRapidsDStates); AutoDemotionBits: 0;
    Attributes: IntelIdleNoC1EPromotion or IntelIdleC1Demotion or IntelIdleChecksFirmware);
  AvotonProcessor: TIntelIdleProcessor = (Entries: @AvotonStates[0]; Count: Length(AvotonStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion or IntelIdleChecksFirmware);
  KnightsLandingProcessor: TIntelIdleProcessor = (Entries: @KnightsLandingStates[0];
    Count: Length(KnightsLandingStates); AutoDemotionBits: 0; Attributes: IntelIdleChecksFirmware);
  BroxtonProcessor: TIntelIdleProcessor = (Entries: @BroxtonStates[0]; Count: Length(BroxtonStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion);
  DenvertonProcessor: TIntelIdleProcessor = (Entries: @DenvertonStates[0]; Count: Length(DenvertonStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion or IntelIdleChecksFirmware);
  TremontProcessor: TIntelIdleProcessor = (Entries: nil; Count: 0;
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion);
  SnowRidgeProcessor: TIntelIdleProcessor = (Entries: @SnowRidgeStates[0]; Count: Length(SnowRidgeStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion or IntelIdleChecksFirmware);
  GrandRidgeProcessor: TIntelIdleProcessor = (Entries: @GrandRidgeStates[0]; Count: Length(GrandRidgeStates);
    AutoDemotionBits: 0; Attributes: IntelIdleNoC1EPromotion or IntelIdleC1Demotion or IntelIdleChecksFirmware);
  SierraForestProcessor: TIntelIdleProcessor = (Entries: @SierraForestStates[0];
    Count: Length(SierraForestStates); AutoDemotionBits: 0;
    Attributes: IntelIdleNoC1EPromotion or IntelIdleC1Demotion or IntelIdleChecksFirmware);

  Models: array[0..52] of TIntelIdleModel = (
    (Model: $1A; Processor: @NehalemServerProcessor; Update: IntelIdleNoUpdate),       { Nehalem EP }
    (Model: $1E; Processor: @NehalemProcessor; Update: IntelIdleNoUpdate),             { Nehalem }
    (Model: $1F; Processor: @NehalemProcessor; Update: IntelIdleNoUpdate),             { Nehalem G }
    (Model: $25; Processor: @NehalemProcessor; Update: IntelIdleNoUpdate),             { Westmere }
    (Model: $2C; Processor: @NehalemServerProcessor; Update: IntelIdleNoUpdate),       { Westmere EP }
    (Model: $2E; Processor: @NehalemServerProcessor; Update: IntelIdleNoUpdate),       { Nehalem EX }
    (Model: $1C; Processor: @BonnellProcessor; Update: IntelIdleNoUpdate),             { Atom Bonnell }
    (Model: $26; Processor: @LincroftProcessor; Update: IntelIdleNoUpdate),            { Atom Lincroft }
    (Model: $2F; Processor: @NehalemServerProcessor; Update: IntelIdleNoUpdate),       { Westmere EX }
    (Model: $2A; Processor: @SandyBridgeProcessor; Update: IntelIdleNoUpdate),         { Sandy Bridge }
    (Model: $2D; Processor: @SandyBridgeServerProcessor; Update: IntelIdleNoUpdate),   { Sandy Bridge X }
    (Model: $36; Processor: @BonnellProcessor; Update: IntelIdleNoUpdate),             { Atom Saltwell }
    (Model: $37; Processor: @BayTrailProcessor; Update: IntelIdleBayCherryTrailDemotion), { Bay Trail }
    (Model: $4A; Processor: @TangierProcessor; Update: IntelIdleNoUpdate),             { Merrifield }
    (Model: $4C; Processor: @CherryTrailProcessor; Update: IntelIdleBayCherryTrailDemotion), { Cherry Trail }
    (Model: $3A; Processor: @IvyBridgeProcessor; Update: IntelIdleNoUpdate),           { Ivy Bridge }
    (Model: $3E; Processor: @IvyTownProcessor; Update: IntelIdleIvyTownPackages),      { Ivy Bridge X }
    (Model: $3C; Processor: @HaswellProcessor; Update: IntelIdleNoUpdate),             { Haswell }
    (Model: $3F; Processor: @HaswellServerProcessor; Update: IntelIdleNoUpdate),       { Haswell X }
    (Model: $45; Processor: @HaswellProcessor; Update: IntelIdleNoUpdate),             { Haswell L }
    (Model: $46; Processor: @HaswellProcessor; Update: IntelIdleNoUpdate),             { Haswell G }
    (Model: $4D; Processor: @AvotonProcessor; Update: IntelIdleNoUpdate),              { Avoton }
    (Model: $3D; Processor: @BroadwellProcessor; Update: IntelIdleNoUpdate),           { Broadwell }
    (Model: $47; Processor: @BroadwellProcessor; Update: IntelIdleNoUpdate),           { Broadwell G }
    (Model: $4F; Processor: @BroadwellServerProcessor; Update: IntelIdleNoUpdate),     { Broadwell X }
    (Model: $56; Processor: @BroadwellServerProcessor; Update: IntelIdleNoUpdate),     { Broadwell D }
    (Model: $4E; Processor: @SkylakeProcessor; Update: IntelIdleNoUpdate),             { Sky Lake L }
    (Model: $5E; Processor: @SkylakeProcessor; Update: IntelIdleSkylakeDesktop),       { Sky Lake }
    (Model: $8E; Processor: @SkylakeProcessor; Update: IntelIdleNoUpdate),             { Kaby Lake L }
    (Model: $9E; Processor: @SkylakeProcessor; Update: IntelIdleNoUpdate),             { Kaby Lake }
    (Model: $55; Processor: @SkylakeServerProcessor; Update: IntelIdleSkylakeServer),  { Sky Lake X }
    (Model: $6A; Processor: @IceLakeServerProcessor; Update: IntelIdleNoUpdate),       { Ice Lake X }
    (Model: $6C; Processor: @IceLakeServerProcessor; Update: IntelIdleNoUpdate),       { Ice Lake D }
    (Model: $97; Processor: @AlderLakeProcessor; Update: IntelIdleNoUpdate),           { Alder Lake }
    (Model: $9A; Processor: @AlderLakeMobileProcessor; Update: IntelIdleNoUpdate),     { Alder Lake L }
    (Model: $AA; Processor: @MeteorLakeMobileProcessor; Update: IntelIdleNoUpdate),    { Meteor Lake L }
    (Model: $CC; Processor: @PantherLakeProcessor; Update: IntelIdleNoUpdate),         { Panther Lake L }
    (Model: $BE; Processor: @GracemontProcessor; Update: IntelIdleNoUpdate),           { Alder Lake N }
    (Model: $8F; Processor: @SapphireRapidsProcessor; Update: IntelIdleSapphireRapids), { Sapphire Rapids }
    (Model: $CF; Processor: @SapphireRapidsProcessor; Update: IntelIdleSapphireRapids), { Emerald Rapids }
    (Model: $AD; Processor: @GraniteRapidsProcessor; Update: IntelIdlePackageC6Redundant), { Granite Rapids X }
    (Model: $AE; Processor: @GraniteRapidsDProcessor; Update: IntelIdlePackageC6Redundant), { Granite Rapids D }
    (Model: $57; Processor: @KnightsLandingProcessor; Update: IntelIdleNoUpdate),      { Knights Landing }
    (Model: $85; Processor: @KnightsLandingProcessor; Update: IntelIdleNoUpdate),      { Knights Mill }
    (Model: $5C; Processor: @BroxtonProcessor; Update: IntelIdleBroxtonResponseLimits), { Apollo Lake }
    (Model: $7A; Processor: @BroxtonProcessor; Update: IntelIdleBroxtonResponseLimits), { Gemini Lake }
    (Model: $5F; Processor: @DenvertonProcessor; Update: IntelIdleNoUpdate),           { Denverton }
    (Model: $96; Processor: @TremontProcessor; Update: IntelIdleNoUpdate),             { Elkhart Lake }
    (Model: $9C; Processor: @TremontProcessor; Update: IntelIdleNoUpdate),             { Jasper Lake }
    (Model: $86; Processor: @SnowRidgeProcessor; Update: IntelIdleNoUpdate),           { Snow Ridge }
    (Model: $B6; Processor: @GrandRidgeProcessor; Update: IntelIdleNoUpdate),          { Grand Ridge }
    (Model: $AF; Processor: @SierraForestProcessor; Update: IntelIdlePackageC6Redundant), { Sierra Forest }
    (Model: $DD; Processor: @SierraForestProcessor; Update: IntelIdlePackageC6Redundant)); { Clearwater Forest }

function FindIntelIdleModel(Family, Model: LongWord): PIntelIdleModel;
var
  Index: Integer;
begin
  Result := nil;
  if Family <> 6 then
    Exit;
  for Index := Low(Models) to High(Models) do
    if Models[Index].Model = Model then
      Exit(@Models[Index]);
end;

end.
