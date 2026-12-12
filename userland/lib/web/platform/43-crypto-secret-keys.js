// Web Cryptography's secret key algorithms (internal.cryptoAlgorithms):
// AES-CTR, AES-CBC, AES-GCM, AES-KW, HMAC, HKDF and PBKDF2, over the
// natives of Web.Script.NativeCryptoCiphers.
(function (natives, global, internal) {
  "use strict";
  if (typeof natives.cryptoHmac !== "function") return;
  const keys = internal.cryptoKeys;
  const encoding = internal.cryptoEncoding;
  const domError = keys.domError;
  const algorithms = internal.cryptoAlgorithms = {};

  function operationError(message) {
    return domError("OperationError", message || "The operation failed for an operation-specific reason");
  }
  function notSupported(message) {
    return domError("NotSupportedError", message || "The format is not supported for this key.");
  }
  function secret(key) {
    return keys.keyRecord(key).handle.bytes;
  }
  function succeeded(result) {
    if (result === null) throw operationError();
    return result;
  }

  // ---- AES ----
  const aesSuffixes = { "AES-CTR": "CTR", "AES-CBC": "CBC", "AES-GCM": "GCM", "AES-KW": "KW" };
  function aesUsages(name) {
    return name === "AES-KW" ? ["wrapKey", "unwrapKey"] : ["encrypt", "decrypt", "wrapKey", "unwrapKey"];
  }
  function checkAesLength(length) {
    if (length !== 128 && length !== 192 && length !== 256)
      throw operationError("AES key length must be 128, 192 or 256 bits.");
  }
  function makeAes(name) {
    return {
      generateKey: function (algorithm, extractable, usages) {
        keys.checkUsages(usages, aesUsages(name));
        checkAesLength(algorithm.length);
        return keys.makeKey("secret", extractable, { name: name, length: algorithm.length }, usages,
          { bytes: keys.randomBytes(algorithm.length / 8) });
      },
      importKey: function (format, keyData, algorithm, extractable, usages) {
        keys.checkUsages(usages, aesUsages(name));
        let bytes;
        if (format === "raw" || format === "raw-secret") {
          bytes = keyData;
          if ([16, 24, 32].indexOf(bytes.length) < 0) throw encoding.dataError("AES key data must be 128, 192 or 256 bits.");
        } else if (format === "jwk") {
          keys.checkJwk(keyData, "oct", extractable, usages, "enc");
          bytes = keys.jwkMember(keyData, "k");
          if ([16, 24, 32].indexOf(bytes.length) < 0) throw encoding.dataError("AES key data must be 128, 192 or 256 bits.");
          if (keyData.alg !== undefined && keyData.alg !== "A" + bytes.length * 8 + aesSuffixes[name])
            throw encoding.dataError("The JWK's alg does not match.");
        } else throw notSupported();
        return keys.makeKey("secret", extractable, { name: name, length: bytes.length * 8 }, usages, { bytes: bytes });
      },
      exportKey: function (format, key) {
        const bytes = secret(key);
        if (format === "raw" || format === "raw-secret") return new Uint8Array(bytes);
        if (format === "jwk")
          return keys.finishJwk({ kty: "oct", k: encoding.base64urlEncode(bytes),
            alg: "A" + bytes.length * 8 + aesSuffixes[name] }, key);
        throw notSupported();
      },
      getKeyLength: function (algorithm) {
        checkAesLength(algorithm.length);
        return algorithm.length;
      }
    };
  }
  function aesCipher(name, encrypt) {
    return function (algorithm, key, data) {
      const bytes = secret(key);
      if (name === "AES-CBC") {
        if (algorithm.iv.length !== 16) throw operationError("The iv must be 16 bytes.");
        return succeeded(natives.cryptoAesCbc(encrypt, bytes, algorithm.iv, data));
      }
      if (name === "AES-CTR") {
        if (algorithm.counter.length !== 16) throw operationError("The counter must be 16 bytes.");
        if (algorithm.length === 0 || algorithm.length > 128)
          throw operationError("The counter length must be 1 to 128 bits.");
        return succeeded(natives.cryptoAesCtr(bytes, algorithm.counter, algorithm.length, data));
      }
      const tagLength = algorithm.tagLength === undefined ? 128 : algorithm.tagLength;
      if ([32, 64, 96, 104, 112, 120, 128].indexOf(tagLength) < 0)
        throw operationError("The tag length is not valid.");
      if (!encrypt && data.length < tagLength / 8) throw operationError("The data is shorter than the tag.");
      const additional = algorithm.additionalData === undefined ? new Uint8Array(0) : algorithm.additionalData;
      return succeeded(natives.cryptoAesGcm(encrypt, bytes, algorithm.iv, data, additional, tagLength / 8));
    };
  }
  for (const name of ["AES-CTR", "AES-CBC", "AES-GCM", "AES-KW"]) {
    const algorithm = makeAes(name);
    if (name === "AES-KW") {
      algorithm.wrapKey = function (parameters, key, data) {
        if (data.length % 8 !== 0 || data.length < 16) throw operationError("The data to wrap must be whole 64-bit blocks.");
        return succeeded(natives.cryptoAesKw(true, secret(key), data));
      };
      algorithm.unwrapKey = function (parameters, key, data) {
        return succeeded(natives.cryptoAesKw(false, secret(key), data));
      };
    } else {
      algorithm.encrypt = aesCipher(name, true);
      algorithm.decrypt = aesCipher(name, false);
    }
    algorithms[name] = algorithm;
  }

  // ---- HMAC ----
  const hashBlockBits = { "SHA-1": 512, "SHA-256": 512, "SHA-384": 1024, "SHA-512": 1024 };
  const hmacJwkNames = { "SHA-1": "HS1", "SHA-256": "HS256", "SHA-384": "HS384", "SHA-512": "HS512" };
  function hmacKey(hash, bytes, length, extractable, usages) {
    return keys.makeKey("secret", extractable, { name: "HMAC", length: length, hash: { name: hash } }, usages,
      { bytes: bytes });
  }
  algorithms.HMAC = {
    generateKey: function (algorithm, extractable, usages) {
      keys.checkUsages(usages, ["sign", "verify"]);
      const length = algorithm.length === undefined ? hashBlockBits[algorithm.hash.name] : algorithm.length;
      if (length === 0) throw operationError("The HMAC key length must not be zero.");
      const bytes = keys.randomBytes(Math.ceil(length / 8));
      if (length % 8 !== 0) bytes[bytes.length - 1] &= 0xff << (8 - length % 8);
      return hmacKey(algorithm.hash.name, bytes, length, extractable, usages);
    },
    importKey: function (format, keyData, algorithm, extractable, usages) {
      keys.checkUsages(usages, ["sign", "verify"]);
      let bytes;
      if (format === "raw" || format === "raw-secret") bytes = keyData;
      else if (format === "jwk") {
        keys.checkJwk(keyData, "oct", extractable, usages, "sig");
        bytes = keys.jwkMember(keyData, "k");
        if (keyData.alg !== undefined && keyData.alg !== hmacJwkNames[algorithm.hash.name])
          throw encoding.dataError("The JWK's alg does not match.");
      } else throw notSupported();
      if (bytes.length === 0) throw encoding.dataError("The HMAC key is empty.");
      let length = bytes.length * 8;
      if (algorithm.length !== undefined) {
        if (algorithm.length > length || algorithm.length <= length - 8)
          throw encoding.dataError("The HMAC key length does not match the data.");
        length = algorithm.length;
      }
      return hmacKey(algorithm.hash.name, bytes, length, extractable, usages);
    },
    exportKey: function (format, key) {
      const bytes = secret(key);
      if (format === "raw" || format === "raw-secret") return new Uint8Array(bytes);
      if (format === "jwk")
        return keys.finishJwk({ kty: "oct", k: encoding.base64urlEncode(bytes),
          alg: hmacJwkNames[keys.keyRecord(key).algorithm.hash.name] }, key);
      throw notSupported();
    },
    sign: function (algorithm, key, data) {
      return natives.cryptoHmac(keys.keyRecord(key).algorithm.hash.name, secret(key), data);
    },
    verify: function (algorithm, key, signature, data) {
      const expected = natives.cryptoHmac(keys.keyRecord(key).algorithm.hash.name, secret(key), data);
      return keys.bytesEqual(expected, signature);
    },
    getKeyLength: function (algorithm) {
      if (algorithm.length === undefined) return hashBlockBits[algorithm.hash.name];
      if (algorithm.length === 0) throw new TypeError("The HMAC key length must not be zero.");
      return algorithm.length;
    }
  };

  // ---- HKDF and PBKDF2: raw key material, never extractable (and not
  // registered for exportKey) ----
  function derivationKey(name) {
    return {
      importKey: function (format, keyData, algorithm, extractable, usages) {
        if (format !== "raw" && format !== "raw-secret") throw notSupported();
        keys.checkUsages(usages, ["deriveKey", "deriveBits"]);
        if (extractable) throw domError("SyntaxError", name + " keys cannot be extractable.");
        return keys.makeKey("secret", false, { name: name }, usages, { bytes: keyData });
      },
      getKeyLength: function () {
        return null;
      }
    };
  }
  function checkDerivedLength(length) {
    if (length === null || length === undefined) throw operationError("A length is needed.");
    if (length % 8 !== 0) throw operationError("The length must be a multiple of 8.");
  }
  algorithms.HKDF = derivationKey("HKDF");
  algorithms.HKDF.deriveBits = function (algorithm, key, length) {
    checkDerivedLength(length);
    return succeeded(natives.cryptoHkdf(algorithm.hash.name, secret(key), algorithm.salt, algorithm.info,
      length / 8));
  };
  algorithms.PBKDF2 = derivationKey("PBKDF2");
  algorithms.PBKDF2.deriveBits = function (algorithm, key, length) {
    checkDerivedLength(length);
    if (algorithm.iterations === 0) throw operationError("The iterations must not be zero.");
    return succeeded(natives.cryptoPbkdf2(algorithm.hash.name, secret(key), algorithm.salt, algorithm.iterations,
      length / 8));
  };
})
