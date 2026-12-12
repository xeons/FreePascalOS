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
  CryptoTest - checks the algorithms libcryptography gained for TLS on
  the host (make crypto-test): Poly1305, ChaCha20-Poly1305, AES-GCM,
  SHA-384, HKDF, X25519, big numbers, RSA, ECDSA (checking and
  signing, P-521 among them), ECDH, Ed25519, SHA-3 and ML-KEM-768, each against
  published known answers or Python's. Prints one line per check and the totals;
  exits with 1 if any failed.
}
program CryptoTest;

{$mode objfpc}
{$H+}

uses
  TestChecks,
  CryptoTest.Aead,
  CryptoTest.KeyDerivation,
  CryptoTest.Signatures,
  CryptoTest.SshSignatures,
  CryptoTest.Curves,
  CryptoTest.PostQuantum;

begin
  TestPoly1305;
  TestChaCha20Poly1305;
  TestAesGcm;
  TestDigests;
  TestHkdf;
  TestX25519;
  TestBigNumbers;
  TestRsa;
  TestRsaPrivate;
  TestEcdsa;
  TestEd25519;
  TestEcdsaSigning;
  TestEcdh;
  TestP521Ecdsa;
  TestSha3;
  TestMlKem;
  FinishChecks('crypto test');
end.
