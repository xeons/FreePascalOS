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
  Key shares of every group the client offers: two shares of a group
  agree on their secret, and the secret fits MaximumSharedSecretLength
  (the buffer the handshakes give it). P-521's 66-byte secret once
  overran a 64-byte buffer on the stack when a server (c.bing.com)
  chose secp521r1.
}
unit TlsTest.KeyShares;

{$mode objfpc}
{$H+}

interface

procedure TestKeyShareSecrets;

implementation

uses
  SysUtils,
  TestChecks,
  Crypto.MlKem,
  Tls.Constants,
  Tls.Errors,
  Tls.KeyShares;

const
  GuardByte = $A5;
  GuardLength = 16;

type
  TGuardedSecret = record
    Secret: array[0..MaximumSharedSecretLength - 1] of Byte;
    Guard: array[0..GuardLength - 1] of Byte;
  end;

function GuardIntact(constref Buffer: TGuardedSecret): Boolean;
var
  Index: Integer;
begin
  Result := True;
  for Index := 0 to GuardLength - 1 do
    if Buffer.Guard[Index] <> GuardByte then
      Exit(False);
end;

procedure CheckEcdhGroup(Group: Word; ExpectedLength: Integer);
var
  Ours, Theirs: TTlsKeyShare;
  OurSecret, TheirSecret: TGuardedSecret;
  OurLength, TheirLength: Integer;
  Name: string;
begin
  Name := 'key shares: ' + GroupName(Group);
  FillChar(OurSecret, SizeOf(OurSecret), GuardByte);
  FillChar(TheirSecret, SizeOf(TheirSecret), GuardByte);
  Check(MakeKeyShare(Group, Ours) and MakeKeyShare(Group, Theirs), Name + ' key pairs');
  Check((CompleteKeyShare(Ours, @Theirs.PublicKey[0], Theirs.PublicLength, @OurSecret.Secret[0], OurLength) =
    TlsErrorNone) and (CompleteKeyShare(Theirs, @Ours.PublicKey[0], Ours.PublicLength, @TheirSecret.Secret[0],
    TheirLength) = TlsErrorNone), Name + ' secrets');
  Check((OurLength = ExpectedLength) and (TheirLength = ExpectedLength) and
    (OurLength <= MaximumSharedSecretLength), Name + ' secret length ' + IntToStr(OurLength));
  Check(CompareByte(OurSecret.Secret[0], TheirSecret.Secret[0], ExpectedLength) = 0, Name + ' both sides agree');
  Check(GuardIntact(OurSecret) and GuardIntact(TheirSecret), Name + ' the secret stays in its buffer');
  WipeKeyShare(Ours);
  WipeKeyShare(Theirs);
end;

procedure TestKeyShareSecrets;
begin
  CheckEcdhGroup(GroupX25519, 32);
  CheckEcdhGroup(GroupSecp256r1, 32);
  CheckEcdhGroup(GroupSecp384r1, 48);
  CheckEcdhGroup(GroupSecp521r1, 66);
  Check(MaximumSharedSecretLength >= MlKemSharedSecretLength + 32,
    'key shares: the hybrid secret fits the buffer too');
end;

end.
