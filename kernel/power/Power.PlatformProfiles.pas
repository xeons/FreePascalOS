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
  The platform profile class (Linux's drivers/acpi/platform_profile.c):
  drivers that set the machine's power and thermal limits for a profile
  (AMD's PMF static slider, a vendor's EC modes) register a handler
  with the profiles they offer. The machine has one profile, the power
  profile (CallSetPowerProfile, Kernel.ProcessorPerformance), and a
  choice applies to every handler that offers it, as Linux's class does
  since it took several handlers. The power profile's three values are
  Linux's low-power, balanced and performance; a handler's other
  profiles (quiet, balanced-performance, cool, custom) are not chosen
  from here.

  A handler registered is given the machine's profile at once when it
  is not balanced (a module loaded after the choice, a restarted
  driver), and every handler is given it again after a resume. Passive
  level: the handlers wait for firmware.
}
unit Power.PlatformProfiles;

{$mode objfpc}

interface

const
  { Linux's enum platform_profile_option. }
  PlatformProfileLowPower = 0;
  PlatformProfileCool = 1;
  PlatformProfileQuiet = 2;
  PlatformProfileBalanced = 3;
  PlatformProfileBalancedPerformance = 4;
  PlatformProfilePerformance = 5;
  PlatformProfileCustom = 6;
  PlatformProfileCount = 7;

type
  TPlatformProfileSet = set of 0..PlatformProfileCount - 1;
  { 0, or a negative error (Linux's): the profile is not set. }
  TSetPlatformProfile = function(Context: Pointer; Profile: LongWord): LongInt;

  PPlatformProfileHandler = ^TPlatformProfileHandler;
  TPlatformProfileHandler = record
    Name: PChar;
    Choices: TPlatformProfileSet;
    SetProfile: TSetPlatformProfile;
    Context: Pointer;
  end;

{ The handler's record stays the caller's until it is unregistered. }
function RegisterPlatformProfileHandler(Handler: PPlatformProfileHandler): Boolean;
procedure UnregisterPlatformProfileHandler(Handler: PPlatformProfileHandler);
{ The machine's platform profile, from the power profile. }
function CurrentPlatformProfile: LongWord;
{ From the power calls: the power profile changed. }
procedure ApplyPlatformProfile;
{ Profile's name, as Linux's sysfs gives it. }
function PlatformProfileName(Profile: LongWord): PChar;
{ The power profile's platform profile. }
function PlatformProfileOfPowerProfile(PowerProfile: LongWord): LongWord;

implementation

uses
  Kernel.Mutex,
  Kernel.PerformancePolicy,
  Kernel.ProcessorPerformance,
  Io.PowerManagement,
  Debug.Output;

const
  MaximumHandlers = 8;
  Names: array[0..PlatformProfileCount - 1] of PChar = ('low-power', 'cool', 'quiet', 'balanced',
    'balanced-performance', 'performance', 'custom');

var
  Lock: TMutex;
  LockReady: Boolean = False;
  Handlers: array[0..MaximumHandlers - 1] of PPlatformProfileHandler;
  HandlerCount: LongInt = 0;
  PowerHandlerRegistered: Boolean = False;

procedure EnsureLock;
begin
  if not LockReady then
  begin
    InitializeMutex(Lock);
    LockReady := True;
  end;
end;

function PlatformProfileName(Profile: LongWord): PChar;
begin
  if Profile < PlatformProfileCount then
    Result := Names[Profile]
  else
    Result := 'unknown';
end;

function PlatformProfileOfPowerProfile(PowerProfile: LongWord): LongWord;
begin
  case PowerProfile of
    ProfilePerformance:
      Result := PlatformProfilePerformance;
    ProfilePowerSaver:
      Result := PlatformProfileLowPower;
  else
    Result := PlatformProfileBalanced;
  end;
end;

function CurrentPlatformProfile: LongWord;
begin
  Result := PlatformProfileOfPowerProfile(CurrentPowerProfile);
end;

procedure Give(Handler: PPlatformProfileHandler; Profile: LongWord);
var
  Status: LongInt;
begin
  if not (Profile in Handler^.Choices) then
    Exit;
  Status := Handler^.SetProfile(Handler^.Context, Profile);
  if Status <> 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('profile');
    DebugWrite(Handler^.Name);
    DebugWrite(' did not take ');
    DebugWrite(PlatformProfileName(Profile));
    DebugWrite(': ');
    DebugWriteSignedDecimal(Status);
    DebugEndMessage;
  end;
end;

procedure GiveAll;
var
  Index: LongInt;
  Profile: LongWord;
begin
  EnsureLock;
  AcquireMutex(Lock);
  Profile := CurrentPlatformProfile;
  for Index := 0 to HandlerCount - 1 do
    Give(Handlers[Index], Profile);
  ReleaseMutex(Lock);
end;

procedure ResumeProfiles(Context: Pointer);
begin
  GiveAll;
end;

function RegisterPlatformProfileHandler(Handler: PPlatformProfileHandler): Boolean;
var
  Profile: LongWord;
begin
  EnsureLock;
  AcquireMutex(Lock);
  Result := HandlerCount < MaximumHandlers;
  if Result then
  begin
    Handlers[HandlerCount] := Handler;
    Inc(HandlerCount);
    Profile := CurrentPlatformProfile;
    if Profile <> PlatformProfileBalanced then
      Give(Handler, Profile);
  end;
  if not PowerHandlerRegistered then
  begin
    PowerHandlerRegistered := True;
    RegisterPowerHandler('platform-profile', PowerStageServices, nil, @ResumeProfiles, nil);
  end;
  ReleaseMutex(Lock);
end;

procedure UnregisterPlatformProfileHandler(Handler: PPlatformProfileHandler);
var
  Index, Last: LongInt;
begin
  EnsureLock;
  AcquireMutex(Lock);
  for Index := HandlerCount - 1 downto 0 do
    if Handlers[Index] = Handler then
    begin
      for Last := Index to HandlerCount - 2 do
        Handlers[Last] := Handlers[Last + 1];
      Dec(HandlerCount);
    end;
  ReleaseMutex(Lock);
end;

procedure ApplyPlatformProfile;
begin
  GiveAll;
end;

end.
