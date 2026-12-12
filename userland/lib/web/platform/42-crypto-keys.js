// Web Cryptography's keys and algorithm parameters (internal.cryptoKeys):
// CryptoKey, the registered algorithms of each operation and the
// normalization of an AlgorithmIdentifier into its operation's
// dictionary (WebIDL conversion: inherited members first, then each
// dictionary's own in alphabetical order).
(function (natives, global, internal) {
  "use strict";
  const token = internal.token;

  function domError(name, message) {
    return internal.domException(message, name);
  }

  // ---- CryptoKey ----
  const keyRecords = new WeakMap();
  // KeyUsage, with the modern algorithms draft's (no algorithm here
  // allows those).
  const keyUsages = ["encrypt", "decrypt", "sign", "verify", "deriveKey", "deriveBits", "wrapKey", "unwrapKey",
    "encapsulateKey", "encapsulateBits", "decapsulateKey", "decapsulateBits"];

  // The algorithm as a script sees it: a fresh copy of each nested
  // object and buffer (a script changing it changes nothing).
  function exposeAlgorithm(algorithm) {
    const result = {};
    for (const key of Object.keys(algorithm)) {
      const value = algorithm[key];
      if (internal.typedArrayName(value) === "Uint8Array") result[key] = new Uint8Array(value);
      else if (value !== null && typeof value === "object") result[key] = exposeAlgorithm(value);
      else result[key] = value;
    }
    return result;
  }

  class CryptoKey {
    constructor() { internal.illegal(); }
    get type() { return record(this).type; }
    get extractable() { return record(this).extractable; }
    get algorithm() {
      const data = record(this);
      if (data.algorithmCache === undefined) data.algorithmCache = exposeAlgorithm(data.algorithm);
      return data.algorithmCache;
    }
    get usages() {
      const data = record(this);
      if (data.usagesCache === undefined) data.usagesCache = data.usages.slice();
      return data.usagesCache;
    }
  }
  function record(key) {
    const data = keyRecords.get(key);
    if (data === undefined) throw new TypeError("Illegal invocation");
    return data;
  }
  internal.finishInterface(CryptoKey, "CryptoKey");

  // Usages in the standard's order, each once.
  function orderUsages(usages) {
    return keyUsages.filter(function (usage) { return usages.indexOf(usage) >= 0; });
  }
  function makeKey(type, extractable, algorithm, usages, handle) {
    const key = Object.create(CryptoKey.prototype);
    keyRecords.set(key, { type: type, extractable: extractable, algorithm: algorithm, usages: orderUsages(usages),
      handle: handle });
    return key;
  }
  function keyRecord(key) {
    return keyRecords.get(key);
  }
  function isKey(value) {
    return keyRecords.has(value);
  }
  function convertUsages(value) {
    if (value === null || typeof value !== "object" || typeof value[Symbol.iterator] !== "function")
      throw new TypeError("The key usages are not a sequence.");
    const list = [];
    for (const item of value) {
      const usage = String(item);
      if (keyUsages.indexOf(usage) < 0)
        throw new TypeError("The provided value '" + usage + "' is not a valid enum value of type KeyUsage.");
      list.push(usage);
    }
    return list;
  }

  // ---- algorithm normalization ----
  // Per operation, the registered algorithms and their parameter
  // dictionaries.
  const registry = {
    digest: { "SHA-1": "Algorithm", "SHA-256": "Algorithm", "SHA-384": "Algorithm", "SHA-512": "Algorithm" },
    sign: { "RSASSA-PKCS1-v1_5": "Algorithm", "RSA-PSS": "RsaPssParams", ECDSA: "EcdsaParams", HMAC: "Algorithm",
      Ed25519: "Algorithm" },
    encrypt: { "RSA-OAEP": "RsaOaepParams", "AES-CTR": "AesCtrParams", "AES-CBC": "AesCbcParams",
      "AES-GCM": "AesGcmParams" },
    deriveBits: { ECDH: "EcdhKeyDeriveParams", X25519: "EcdhKeyDeriveParams", HKDF: "HkdfParams",
      PBKDF2: "Pbkdf2Params" },
    wrapKey: { "AES-KW": "Algorithm" },
    generateKey: { "RSASSA-PKCS1-v1_5": "RsaHashedKeyGenParams", "RSA-PSS": "RsaHashedKeyGenParams",
      "RSA-OAEP": "RsaHashedKeyGenParams", ECDSA: "EcKeyGenParams", ECDH: "EcKeyGenParams",
      "AES-CTR": "AesKeyGenParams", "AES-CBC": "AesKeyGenParams", "AES-GCM": "AesKeyGenParams",
      "AES-KW": "AesKeyGenParams", HMAC: "HmacKeyGenParams", Ed25519: "Algorithm", X25519: "Algorithm" },
    importKey: { "RSASSA-PKCS1-v1_5": "RsaHashedImportParams", "RSA-PSS": "RsaHashedImportParams",
      "RSA-OAEP": "RsaHashedImportParams", ECDSA: "EcKeyImportParams", ECDH: "EcKeyImportParams",
      "AES-CTR": "Algorithm", "AES-CBC": "Algorithm", "AES-GCM": "Algorithm", "AES-KW": "Algorithm",
      HMAC: "HmacImportParams", HKDF: "Algorithm", PBKDF2: "Algorithm", Ed25519: "Algorithm", X25519: "Algorithm" },
    "get key length": { "AES-CTR": "AesDerivedKeyParams", "AES-CBC": "AesDerivedKeyParams",
      "AES-GCM": "AesDerivedKeyParams", "AES-KW": "AesDerivedKeyParams", HMAC: "HmacImportParams",
      HKDF: "Algorithm", PBKDF2: "Algorithm" }
  };
  registry.verify = registry.sign;
  registry.decrypt = registry.encrypt;
  registry.unwrapKey = registry.wrapKey;

  // Members: [name, type, required].
  const dictionaries = {
    Algorithm: [],
    AesCbcParams: [["iv", "buffer", true]],
    AesCtrParams: [["counter", "buffer", true], ["length", "octet", true]],
    AesGcmParams: [["additionalData", "buffer", false], ["iv", "buffer", true], ["tagLength", "octet", false]],
    AesKeyGenParams: [["length", "unsigned short", true]],
    AesDerivedKeyParams: [["length", "unsigned short", true]],
    HmacImportParams: [["hash", "hash", true], ["length", "unsigned long", false]],
    HmacKeyGenParams: [["hash", "hash", true], ["length", "unsigned long", false]],
    RsaHashedKeyGenParams: [["modulusLength", "unsigned long", true], ["publicExponent", "BigInteger", true],
      ["hash", "hash", true]],
    RsaHashedImportParams: [["hash", "hash", true]],
    RsaPssParams: [["saltLength", "unsigned long", true]],
    RsaOaepParams: [["label", "buffer", false]],
    EcKeyGenParams: [["namedCurve", "string", true]],
    EcKeyImportParams: [["namedCurve", "string", true]],
    EcdsaParams: [["hash", "hash", true]],
    EcdhKeyDeriveParams: [["public", "CryptoKey", true]],
    HkdfParams: [["hash", "hash", true], ["info", "buffer", true], ["salt", "buffer", true]],
    Pbkdf2Params: [["hash", "hash", true], ["iterations", "unsigned long", true], ["salt", "buffer", true]]
  };
  const ranges = { octet: 255, "unsigned short": 65535, "unsigned long": 4294967295 };

  function enforceRange(value, type, member) {
    const number = Number(value);
    if (!Number.isFinite(number))
      throw new TypeError("The member " + member + " is not a finite number.");
    const whole = Math.trunc(number);
    if (whole < 0 || whole > ranges[type])
      throw new TypeError("The member " + member + " is outside the range of " + type + ".");
    return whole;
  }

  function convertMember(value, type, member) {
    switch (type) {
      case "buffer":
        if (!internal.isBufferSource(value))
          throw new TypeError("The member " + member + " is not a BufferSource.");
        return internal.bufferBytes(value);
      case "octet":
      case "unsigned short":
      case "unsigned long":
        return enforceRange(value, type, member);
      case "BigInteger":
        if (internal.typedArrayName(value) !== "Uint8Array") throw new TypeError("The member " + member + " is not a Uint8Array.");
        return new Uint8Array(value);
      case "string":
        return String(value);
      case "CryptoKey":
        if (!isKey(value)) throw new TypeError("The member " + member + " is not a CryptoKey.");
        return value;
      case "hash":
        return normalize(value, "digest");
    }
    return value;
  }

  // normalize an algorithm (WebCrypto's "normalize an algorithm").
  function normalize(algorithm, operation) {
    if (typeof algorithm === "string") return normalize({ name: algorithm }, operation);
    if (algorithm === null || (typeof algorithm !== "object" && typeof algorithm !== "function"))
      throw new TypeError("The algorithm is not an object or a string.");
    const nameValue = algorithm.name;
    if (nameValue === undefined) throw new TypeError("The algorithm has no name.");
    const name = String(nameValue);
    const table = registry[operation];
    let registered = null;
    for (const key of Object.keys(table))
      if (key.toUpperCase() === name.toUpperCase()) registered = key;
    if (registered === null) throw domError("NotSupportedError", "Unrecognized algorithm name");
    const result = { name: registered };
    for (const member of dictionaries[table[registered]]) {
      const value = algorithm[member[0]];
      if (value === undefined) {
        if (member[2]) throw new TypeError("The algorithm's member " + member[0] + " is required.");
        continue;
      }
      result[member[0]] = convertMember(value, member[1], member[0]);
    }
    return result;
  }

  // ---- shared by the algorithms ----
  function checkUsages(usages, allowed) {
    for (const usage of usages)
      if (allowed.indexOf(usage) < 0)
        throw domError("SyntaxError", "Cannot create a key using the specified key usages.");
  }
  function randomBytes(count) {
    return global.crypto.getRandomValues(new Uint8Array(count));
  }
  // JsonWebKey's conversion: members in alphabetical order.
  function convertJwk(value) {
    if (value === null || typeof value !== "object" || internal.isBufferSource(value))
      throw new TypeError("The key data is not a JsonWebKey.");
    const jwk = {};
    const names = ["alg", "crv", "d", "dp", "dq", "e", "ext", "k", "key_ops", "kty", "n", "oth", "p", "q", "qi",
      "use", "x", "y"];
    for (const name of names) {
      const member = value[name];
      if (member === undefined) continue;
      if (name === "ext") jwk.ext = Boolean(member);
      else if (name === "key_ops") {
        if (member === null || typeof member !== "object" || typeof member[Symbol.iterator] !== "function")
          throw new TypeError("key_ops is not a sequence.");
        jwk.key_ops = Array.from(member, String);
      } else if (name === "oth") jwk.oth = member;
      else jwk[name] = String(member);
    }
    return jwk;
  }
  // The checks every JWK import makes: its kty, use, key_ops and ext.
  function checkJwk(jwk, kty, extractable, usages, use) {
    if (jwk.kty !== kty) throw internal.cryptoEncoding.dataError("The JWK's kty is not " + kty + ".");
    if (usages.length > 0 && jwk.use !== undefined && jwk.use !== use)
      throw internal.cryptoEncoding.dataError("The JWK's use does not allow these usages.");
    if (jwk.key_ops !== undefined) {
      for (let index = 0; index < jwk.key_ops.length; index++)
        if (jwk.key_ops.indexOf(jwk.key_ops[index]) !== index)
          throw internal.cryptoEncoding.dataError("The JWK's key_ops has a repeated value.");
      for (const usage of usages)
        if (jwk.key_ops.indexOf(usage) < 0)
          throw internal.cryptoEncoding.dataError("The JWK's key_ops does not allow these usages.");
    }
    if (jwk.ext === false && extractable)
      throw internal.cryptoEncoding.dataError("The JWK is not extractable.");
  }
  function jwkMember(jwk, name) {
    if (jwk[name] === undefined) throw internal.cryptoEncoding.dataError("The JWK has no " + name + ".");
    return internal.cryptoEncoding.base64urlDecode(jwk[name]);
  }
  // A JWK's closing members, as exportKey makes them.
  function finishJwk(jwk, key) {
    const data = keyRecord(key);
    jwk.key_ops = data.usages.slice();
    jwk.ext = data.extractable;
    return jwk;
  }
  function bytesEqual(first, second) {
    if (first.length !== second.length) return false;
    for (let index = 0; index < first.length; index++) if (first[index] !== second[index]) return false;
    return true;
  }

  internal.cryptoKeys = {
    checkUsages: checkUsages,
    randomBytes: randomBytes,
    convertJwk: convertJwk,
    checkJwk: checkJwk,
    jwkMember: jwkMember,
    finishJwk: finishJwk,
    bytesEqual: bytesEqual,
    makeKey: makeKey,
    keyRecord: keyRecord,
    isKey: isKey,
    convertUsages: convertUsages,
    normalize: normalize,
    domError: domError,
    keyUsages: keyUsages
  };
  internal.CryptoKey = CryptoKey;
})
