// SubtleCrypto: known answers (RFC 4231 HMAC, RFC 6070 PBKDF2, RFC 5869
// HKDF, RFC 8032 Ed25519) and round trips of every algorithm, key
// formats and the errors the standard names.
var subtle = crypto.subtle;
var results = {};
function hex(buffer) {
  return Array.from(new Uint8Array(buffer), function (byte) { return (byte < 16 ? "0" : "") + byte.toString(16); })
    .join("");
}
function bytes(text) {
  var output = new Uint8Array(text.length / 2);
  for (var index = 0; index < output.length; index++) output[index] = parseInt(text.substr(index * 2, 2), 16);
  return output;
}
var encoder = new TextEncoder();
function record(name, promise) {
  results[name] = "pending";
  promise.then(function (value) { results[name] = value; }, function (error) {
    results[name] = "error " + (error && error.name) + ": " + (error && error.message);
  });
}
function errorName(promise) {
  return promise.then(function () { return "resolved"; }, function (error) { return error.name; });
}

check("CryptoKey interface", typeof CryptoKey === "function" && subtle instanceof SubtleCrypto);

record("digest", subtle.digest("SHA-256", encoder.encode("abc")).then(hex));

record("hmac", subtle.importKey("raw", encoder.encode("Jefe"), { name: "HMAC", hash: "SHA-256" }, true,
  ["sign", "verify"]).then(function (key) {
  results.hmacAlgorithm = key.algorithm;
  results.hmacCached = key.algorithm === key.algorithm && key.usages === key.usages;
  return subtle.sign("HMAC", key, encoder.encode("what do ya want for nothing?")).then(function (signature) {
    return subtle.verify("HMAC", key, signature, encoder.encode("what do ya want for nothing?")).then(function (ok) {
      return hex(signature) + " " + ok;
    });
  });
}));

record("pbkdf2", subtle.importKey("raw", encoder.encode("password"), "PBKDF2", false, ["deriveBits"])
  .then(function (key) {
    return subtle.deriveBits({ name: "PBKDF2", hash: "SHA-1", salt: encoder.encode("salt"), iterations: 1 }, key, 160);
  }).then(hex));

record("pbkdf2Many", subtle.importKey("raw", encoder.encode("password"), "PBKDF2", false, ["deriveBits"])
  .then(function (key) {
    var started = performance.now();
    return subtle.deriveBits({ name: "PBKDF2", hash: "SHA-1", salt: encoder.encode("salt"), iterations: 100000 },
      key, 160).then(function (bits) {
      results.pbkdf2Time = performance.now() - started;
      return subtle.deriveBits({ name: "PBKDF2", hash: "SHA-1", salt: encoder.encode("salt"), iterations: 4096 },
        key, 160);
    });
  }).then(hex));

record("hkdf", subtle.importKey("raw", bytes("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b"), "HKDF", false,
  ["deriveBits"]).then(function (key) {
  return subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt: bytes("000102030405060708090a0b0c"),
    info: bytes("f0f1f2f3f4f5f6f7f8f9") }, key, 336);
}).then(hex));

function aesRoundTrip(name, parameters) {
  return subtle.generateKey({ name: name, length: 256 }, true, ["encrypt", "decrypt"]).then(function (key) {
    return subtle.encrypt(parameters, key, encoder.encode("attack at dawn")).then(function (sealed) {
      return subtle.decrypt(parameters, key, sealed).then(function (plain) {
        return new TextDecoder().decode(plain) + " " + sealed.byteLength;
      });
    });
  });
}
record("aesGcm", aesRoundTrip("AES-GCM", { name: "AES-GCM", iv: new Uint8Array(12), additionalData: bytes("01") }));
record("aesGcmLongIv", aesRoundTrip("AES-GCM", { name: "AES-GCM", iv: new Uint8Array(32), tagLength: 96 }));
record("aesCbc", aesRoundTrip("AES-CBC", { name: "AES-CBC", iv: new Uint8Array(16) }));
record("aesCtr", aesRoundTrip("AES-CTR", { name: "AES-CTR", counter: new Uint8Array(16), length: 64 }));
record("gcmTampered", subtle.generateKey({ name: "AES-GCM", length: 128 }, false, ["encrypt", "decrypt"])
  .then(function (key) {
    var iv = new Uint8Array(12);
    return subtle.encrypt({ name: "AES-GCM", iv: iv }, key, encoder.encode("x")).then(function (sealed) {
      var changed = new Uint8Array(sealed);
      changed[0] ^= 1;
      return errorName(subtle.decrypt({ name: "AES-GCM", iv: iv }, key, changed));
    });
  }));

record("aesKw", Promise.all([
  subtle.generateKey({ name: "AES-KW", length: 128 }, false, ["wrapKey", "unwrapKey"]),
  subtle.importKey("raw", bytes("000102030405060708090a0b0c0d0e0f"), "AES-GCM", true, ["encrypt"])
]).then(function (pair) {
  return subtle.wrapKey("raw", pair[1], pair[0], "AES-KW").then(function (wrapped) {
    return subtle.unwrapKey("raw", wrapped, pair[0], "AES-KW", "AES-GCM", true, ["encrypt"]);
  }).then(function (key) { return subtle.exportKey("raw", key); }).then(hex);
}));

record("ecdsa", subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])
  .then(function (pair) {
    var data = encoder.encode("message");
    return subtle.sign({ name: "ECDSA", hash: "SHA-256" }, pair.privateKey, data).then(function (signature) {
      return Promise.all([subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pair.publicKey, signature, data),
        subtle.exportKey("jwk", pair.privateKey), subtle.exportKey("spki", pair.publicKey), signature.byteLength]);
    }).then(function (outcome) {
      return subtle.importKey("jwk", outcome[1], { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"])
        .then(function (imported) {
          return subtle.importKey("spki", outcome[2], { name: "ECDSA", namedCurve: "P-256" }, true, ["verify"])
            .then(function (publicKey) {
              return outcome[0] + " " + outcome[1].crv + " " + outcome[3] + " " + imported.type + " " +
                publicKey.algorithm.namedCurve;
            });
        });
    });
  }));

function agree(algorithm, usages) {
  return Promise.all([subtle.generateKey(algorithm, false, usages), subtle.generateKey(algorithm, false, usages)])
    .then(function (pairs) {
      return Promise.all([
        subtle.deriveBits({ name: algorithm.name, public: pairs[1].publicKey }, pairs[0].privateKey, null),
        subtle.deriveBits({ name: algorithm.name, public: pairs[0].publicKey }, pairs[1].privateKey, null)
      ]);
    }).then(function (secrets) { return hex(secrets[0]) === hex(secrets[1]) && secrets[0].byteLength; });
}
record("ecdh", agree({ name: "ECDH", namedCurve: "P-384" }, ["deriveBits"]));
record("x25519", agree({ name: "X25519" }, ["deriveBits"]));

record("ed25519", subtle.importKey("jwk", { kty: "OKP", crv: "Ed25519",
  d: "nWGxne_9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A", x: "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo" },
"Ed25519", false, ["sign"]).then(function (key) {
  return subtle.sign("Ed25519", key, new Uint8Array(0));
}).then(hex));

record("rsa", subtle.generateKey({ name: "RSASSA-PKCS1-v1_5", modulusLength: 1024,
  publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" }, true, ["sign", "verify"]).then(function (pair) {
  var data = encoder.encode("message");
  return subtle.sign("RSASSA-PKCS1-v1_5", pair.privateKey, data).then(function (signature) {
    return Promise.all([subtle.verify("RSASSA-PKCS1-v1_5", pair.publicKey, signature, data),
      subtle.exportKey("pkcs8", pair.privateKey), subtle.exportKey("jwk", pair.publicKey)]);
  }).then(function (outcome) {
    return subtle.importKey("pkcs8", outcome[1], { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"])
      .then(function (imported) {
        return outcome[0] + " " + outcome[2].alg + " " + outcome[2].e + " " + imported.algorithm.modulusLength +
          " " + pair.publicKey.algorithm.publicExponent.join(",");
      });
  });
}));

record("rsaOaep", subtle.generateKey({ name: "RSA-OAEP", modulusLength: 1024,
  publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-1" }, false, ["encrypt", "decrypt"]).then(function (pair) {
  return subtle.encrypt({ name: "RSA-OAEP", label: bytes("aa") }, pair.publicKey, encoder.encode("secret"))
    .then(function (sealed) {
      return subtle.decrypt({ name: "RSA-OAEP", label: bytes("aa") }, pair.privateKey, sealed);
    }).then(function (plain) { return new TextDecoder().decode(plain); });
}));

record("rsaPss", subtle.generateKey({ name: "RSA-PSS", modulusLength: 1024,
  publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-1" }, false, ["sign", "verify"]).then(function (pair) {
  var data = encoder.encode("message");
  return subtle.sign({ name: "RSA-PSS", saltLength: 20 }, pair.privateKey, data).then(function (signature) {
    return subtle.verify({ name: "RSA-PSS", saltLength: 20 }, pair.publicKey, signature, encoder.encode("other"));
  });
}));

record("notExtractable", subtle.generateKey({ name: "AES-CBC", length: 128 }, false, ["encrypt"])
  .then(function (key) { return errorName(subtle.exportKey("raw", key)); }));
record("emptyUsages", errorName(subtle.generateKey({ name: "AES-CBC", length: 128 }, false, [])));
record("badUsage", errorName(subtle.generateKey({ name: "HMAC", hash: "SHA-1" }, false, ["encrypt"])));
record("unknown", errorName(subtle.generateKey({ name: "AES-XTS", length: 128 }, false, ["encrypt"])));
record("badLength", errorName(subtle.generateKey({ name: "AES-CBC", length: 100 }, false, ["encrypt"])));
record("missingMember", errorName(subtle.generateKey({ name: "AES-CBC" }, false, ["encrypt"])));
record("hkdfExport", subtle.importKey("raw", new Uint8Array(4), "HKDF", false, ["deriveBits"])
  .then(function (key) { return errorName(subtle.exportKey("raw", key)); }));
record("wrongKey", subtle.generateKey({ name: "AES-CBC", length: 128 }, false, ["encrypt"]).then(function (key) {
  return errorName(subtle.encrypt({ name: "AES-GCM", iv: new Uint8Array(12) }, key, new Uint8Array(1)));
}));

function after() {
  check("digest", results.digest === "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
  check("HMAC known answer", results.hmac ===
    "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843 true");
  check("HMAC algorithm", results.hmacAlgorithm && results.hmacAlgorithm.name === "HMAC" &&
    results.hmacAlgorithm.hash.name === "SHA-256" && results.hmacAlgorithm.length === 32);
  check("algorithm and usages cached", results.hmacCached === true);
  check("PBKDF2 known answer", results.pbkdf2 === "0c60c80f961f0e71f3a9b524af6012062fe037a6");
  check("PBKDF2 4096 iterations", results.pbkdf2Many === "4b007901b765489abead49d926f721d065a429c1");
  check("HKDF known answer", results.hkdf ===
    "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865");
  check("AES-GCM round trip", results.aesGcm === "attack at dawn 30");
  check("AES-GCM long iv, short tag", results.aesGcmLongIv === "attack at dawn 26");
  check("AES-CBC round trip", results.aesCbc === "attack at dawn 16");
  check("AES-CTR round trip", results.aesCtr === "attack at dawn 14");
  check("AES-GCM tampered", results.gcmTampered === "OperationError");
  check("AES-KW wrap and unwrap", results.aesKw === "000102030405060708090a0b0c0d0e0f");
  check("ECDSA: sign, verify, jwk and spki", results.ecdsa === "true P-256 64 private P-256");
  check("ECDH agreement", results.ecdh === 48);
  check("X25519 agreement", results.x25519 === 32);
  check("Ed25519 known answer", results.ed25519 === "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155" +
    "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b");
  check("RSASSA-PKCS1-v1_5: sign, verify, pkcs8 and jwk", results.rsa === "true RS256 AQAB 1024 1,0,1");
  check("RSA-OAEP round trip", results.rsaOaep === "secret");
  check("RSA-PSS rejects other data", results.rsaPss === false);
  check("not extractable", results.notExtractable === "InvalidAccessError");
  check("empty usages", results.emptyUsages === "SyntaxError");
  check("bad usage", results.badUsage === "SyntaxError");
  check("unknown algorithm", results.unknown === "NotSupportedError");
  check("bad AES length", results.badLength === "OperationError");
  check("missing member", results.missingMember === "TypeError");
  check("HKDF not exportable", results.hkdfExport === "NotSupportedError");
  check("key of another algorithm", results.wrongKey === "InvalidAccessError");
  for (var name in results)
    if (typeof results[name] === "string" && results[name].indexOf("error ") === 0) check(name + ": " + results[name], false);
}
