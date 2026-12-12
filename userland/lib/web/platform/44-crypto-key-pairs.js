// Web Cryptography's public key algorithms (internal.cryptoAlgorithms):
// RSASSA-PKCS1-v1_5, RSA-PSS, RSA-OAEP, ECDSA, ECDH, Ed25519 and X25519,
// over the natives of Web.Script.NativeCryptoKeys. Key formats: spki,
// pkcs8 and jwk, and raw for elliptic curve public keys.
(function (natives, global, internal) {
  "use strict";
  const algorithms = internal.cryptoAlgorithms;
  if (algorithms === undefined || typeof natives.cryptoRsaSign !== "function") return;
  const keys = internal.cryptoKeys;
  const encoding = internal.cryptoEncoding;
  const domError = keys.domError;
  const dataError = encoding.dataError;

  function operationError(message) {
    return domError("OperationError", message || "The operation failed for an operation-specific reason");
  }
  function notSupported(message) {
    return domError("NotSupportedError", message || "The format is not supported for this key.");
  }
  function invalidAccess(message) {
    return domError("InvalidAccessError", message);
  }
  function handle(key) {
    return keys.keyRecord(key).handle;
  }
  function makePair(publicKey, privateKey) {
    return { publicKey: publicKey, privateKey: privateKey };
  }
  function intersect(usages, allowed) {
    return usages.filter(function (usage) { return allowed.indexOf(usage) >= 0; });
  }
  // A key's usages are those of its type: anything else is a SyntaxError.
  function checkTypeUsages(type, usages, kind) {
    keys.checkUsages(usages, type === "public" ? kind.publicUsages : kind.privateUsages);
  }
  function bitLength(bytes) {
    let start = 0;
    while (start < bytes.length && bytes[start] === 0) start++;
    if (start === bytes.length) return 0;
    return (bytes.length - start - 1) * 8 + (32 - Math.clz32(bytes[start]));
  }
  function trimmed(bytes) {
    let start = 0;
    while (start < bytes.length - 1 && bytes[start] === 0) start++;
    return bytes.slice(start);
  }

  // ---- RSA ----
  const rsaKinds = {
    "RSASSA-PKCS1-v1_5": { publicUsages: ["verify"], privateUsages: ["sign"], use: "sig", jwkPrefix: "RS" },
    "RSA-PSS": { publicUsages: ["verify"], privateUsages: ["sign"], use: "sig", jwkPrefix: "PS" },
    "RSA-OAEP": { publicUsages: ["encrypt", "wrapKey"], privateUsages: ["decrypt", "unwrapKey"], use: "enc",
      jwkPrefix: "RSA-OAEP" }
  };
  function rsaJwkAlg(name, hash) {
    const bits = hash.slice(4);
    if (name === "RSA-OAEP") return hash === "SHA-1" ? "RSA-OAEP" : "RSA-OAEP-" + bits;
    return rsaKinds[name].jwkPrefix + (hash === "SHA-1" ? "1" : bits);
  }
  function rsaAlgorithm(name, hash, parts) {
    return { name: name, modulusLength: bitLength(parts.n), publicExponent: trimmed(parts.e), hash: { name: hash } };
  }
  function rsaKey(name, type, hash, parts, extractable, usages) {
    return keys.makeKey(type, extractable, rsaAlgorithm(name, hash, parts), usages, parts);
  }
  function makeRsa(name) {
    const kind = rsaKinds[name];
    const algorithm = {
      generateKey: function (parameters, extractable, usages) {
        keys.checkUsages(usages, kind.publicUsages.concat(kind.privateUsages));
        let exponent = 0;
        for (const byte of parameters.publicExponent) exponent = exponent * 256 + byte;
        if (exponent !== 3 && exponent !== 65537) throw operationError("The public exponent must be 3 or 65537.");
        if (parameters.modulusLength < 256 || parameters.modulusLength > 8192 || parameters.modulusLength % 8 !== 0)
          throw operationError("The modulus length is not supported.");
        const values = natives.cryptoRsaGenerate(parameters.modulusLength, exponent);
        if (values === null) throw operationError();
        const parts = {};
        encoding.rsaPrivateFields.forEach(function (field, index) { parts[field] = values[index]; });
        const hash = parameters.hash.name;
        return makePair(rsaKey(name, "public", hash, { n: parts.n, e: parts.e }, true,
          intersect(usages, kind.publicUsages)),
          rsaKey(name, "private", hash, parts, extractable, intersect(usages, kind.privateUsages)));
      },
      importKey: function (format, keyData, parameters, extractable, usages) {
        const hash = parameters.hash.name;
        let type;
        let parts;
        if (format === "spki") {
          const info = encoding.parseSpki(keyData);
          if (info.algorithm !== encoding.oids.rsaEncryption) throw dataError("Not an RSA key.");
          type = "public";
          parts = encoding.parseRsaPublicKey(info.key);
        } else if (format === "pkcs8") {
          const info = encoding.parsePkcs8(keyData);
          if (info.algorithm !== encoding.oids.rsaEncryption) throw dataError("Not an RSA key.");
          type = "private";
          parts = encoding.parseRsaPrivateKey(info.key);
        } else if (format === "jwk") {
          type = keyData.d === undefined ? "public" : "private";
          checkTypeUsages(type, usages, kind);
          keys.checkJwk(keyData, "RSA", extractable, usages, kind.use);
          if (keyData.alg !== undefined && keyData.alg !== rsaJwkAlg(name, hash))
            throw dataError("The JWK's alg does not match.");
          if (keyData.oth !== undefined) throw notSupported("Keys of more than two primes are not supported.");
          parts = { n: keys.jwkMember(keyData, "n"), e: keys.jwkMember(keyData, "e") };
          if (type === "private")
            for (const field of ["d", "p", "q", "dp", "dq", "qi"]) parts[field] = keys.jwkMember(keyData, field);
        } else throw notSupported();
        checkTypeUsages(type, usages, kind);
        if (bitLength(parts.n) < 256 || bitLength(parts.e) < 2) throw dataError("The RSA key is not valid.");
        return rsaKey(name, type, hash, parts, extractable, usages);
      },
      exportKey: function (format, key) {
        const data = keys.keyRecord(key);
        const parts = data.handle;
        if (format === "spki") {
          if (data.type !== "public") throw invalidAccess("Only a public key exports as spki.");
          return encoding.encodeSpki(encoding.oids.rsaEncryption, encoding.nullElement,
            encoding.encodeRsaPublicKey(parts));
        }
        if (format === "pkcs8") {
          if (data.type !== "private") throw invalidAccess("Only a private key exports as pkcs8.");
          return encoding.encodePkcs8(encoding.oids.rsaEncryption, encoding.nullElement,
            encoding.encodeRsaPrivateKey(parts));
        }
        if (format === "jwk") {
          const jwk = { kty: "RSA", alg: rsaJwkAlg(name, data.algorithm.hash.name) };
          const fields = data.type === "private" ? encoding.rsaPrivateFields : ["n", "e"];
          for (const field of fields) jwk[field] = encoding.base64urlEncode(trimmed(parts[field]));
          return keys.finishJwk(jwk, key);
        }
        throw notSupported();
      }
    };
    if (name === "RSA-OAEP") {
      algorithm.encrypt = function (parameters, key, data) {
        if (keys.keyRecord(key).type !== "public") throw invalidAccess("The key is not a public key.");
        const label = parameters.label === undefined ? new Uint8Array(0) : parameters.label;
        const result = natives.cryptoRsaEncrypt(keys.keyRecord(key).algorithm.hash.name, handle(key).n,
          handle(key).e, label, data);
        if (result === null) throw operationError();
        return result;
      };
      algorithm.decrypt = function (parameters, key, data) {
        if (keys.keyRecord(key).type !== "private") throw invalidAccess("The key is not a private key.");
        const label = parameters.label === undefined ? new Uint8Array(0) : parameters.label;
        const result = natives.cryptoRsaDecrypt(keys.keyRecord(key).algorithm.hash.name, handle(key).n,
          handle(key).d, label, data);
        if (result === null) throw operationError();
        return result;
      };
    } else {
      const pss = name === "RSA-PSS";
      algorithm.sign = function (parameters, key, data) {
        if (keys.keyRecord(key).type !== "private") throw invalidAccess("The key is not a private key.");
        const result = natives.cryptoRsaSign(pss, keys.keyRecord(key).algorithm.hash.name, handle(key).n,
          handle(key).d, data, pss ? parameters.saltLength : 0);
        if (result === null) throw operationError();
        return result;
      };
      algorithm.verify = function (parameters, key, signature, data) {
        if (keys.keyRecord(key).type !== "public") throw invalidAccess("The key is not a public key.");
        return natives.cryptoRsaVerify(pss, keys.keyRecord(key).algorithm.hash.name, handle(key).n, handle(key).e,
          signature, data, pss ? parameters.saltLength : 0);
      };
    }
    return algorithm;
  }
  for (const name of Object.keys(rsaKinds)) algorithms[name] = makeRsa(name);

  // ---- ECDSA and ECDH ----
  const curveSizes = { "P-256": 32, "P-384": 48, "P-521": 66 };
  const ecdsaJwkNames = { "P-256": "ES256", "P-384": "ES384", "P-521": "ES512" };
  const ecKinds = {
    ECDSA: { publicUsages: ["verify"], privateUsages: ["sign"] },
    ECDH: { publicUsages: [], privateUsages: ["deriveKey", "deriveBits"] }
  };
  function checkCurve(curve) {
    if (curveSizes[curve] === undefined) throw notSupported("The named curve is not supported.");
  }
  function checkPoint(curve, point) {
    if (point.length !== 1 + 2 * curveSizes[curve] || !natives.cryptoEcValidate(curve, point))
      throw dataError("The point is not on the curve.");
  }
  function publicPointOf(curve, d) {
    if (d.length !== curveSizes[curve]) throw dataError("The private key is not valid.");
    const point = natives.cryptoEcPublic(curve, d);
    if (point === null) throw dataError("The private key is not valid.");
    return point;
  }
  function makeEc(name) {
    const kind = ecKinds[name];
    function ecKey(type, curve, material, extractable, usages) {
      return keys.makeKey(type, extractable, { name: name, namedCurve: curve }, usages, material);
    }
    const algorithm = {
      generateKey: function (parameters, extractable, usages) {
        keys.checkUsages(usages, kind.publicUsages.concat(kind.privateUsages));
        const curve = parameters.namedCurve;
        checkCurve(curve);
        const d = natives.cryptoEcGenerate(curve);
        const point = natives.cryptoEcPublic(curve, d);
        return makePair(ecKey("public", curve, { curve: curve, point: point }, true,
          intersect(usages, kind.publicUsages)),
          ecKey("private", curve, { curve: curve, point: point, d: d }, extractable,
            intersect(usages, kind.privateUsages)));
      },
      importKey: function (format, keyData, parameters, extractable, usages) {
        const curve = parameters.namedCurve;
        checkCurve(curve);
        let type;
        let material;
        if (format === "raw" || format === "raw-public") {
          type = "public";
          checkTypeUsages(type, usages, kind);
          checkPoint(curve, keyData);
          material = { curve: curve, point: keyData };
        } else if (format === "spki" || format === "pkcs8") {
          type = format === "spki" ? "public" : "private";
          checkTypeUsages(type, usages, kind);
          const info = format === "spki" ? encoding.parseSpki(keyData) : encoding.parsePkcs8(keyData);
          if (info.algorithm !== encoding.oids.ecPublicKey || info.parameters === null)
            throw dataError("Not an elliptic curve key.");
          const keyCurve = encoding.curveOfOid(encoding.readOid(info.parameters));
          if (keyCurve === null) throw notSupported("The named curve is not supported.");
          if (keyCurve !== curve) throw dataError("The key's curve is not the named curve.");
          if (type === "public") {
            checkPoint(curve, info.key);
            material = { curve: curve, point: info.key };
          } else {
            const inner = encoding.parseEcPrivateKey(info.key);
            if (inner.curve !== null && encoding.curveOfOid(inner.curve) !== curve)
              throw dataError("The key's curve is not the named curve.");
            const point = publicPointOf(curve, inner.d);
            if (inner.point !== null && !keys.bytesEqual(inner.point, point))
              throw dataError("The public key does not match the private key.");
            material = { curve: curve, point: point, d: inner.d };
          }
        } else if (format === "jwk") {
          type = keyData.d === undefined ? "public" : "private";
          checkTypeUsages(type, usages, kind);
          keys.checkJwk(keyData, "EC", extractable, usages, name === "ECDSA" ? "sig" : "enc");
          if (keyData.crv !== curve) throw dataError("The JWK's crv is not the named curve.");
          if (name === "ECDSA" && keyData.alg !== undefined && keyData.alg !== ecdsaJwkNames[curve])
            throw dataError("The JWK's alg does not match.");
          const x = keys.jwkMember(keyData, "x");
          const y = keys.jwkMember(keyData, "y");
          if (x.length !== curveSizes[curve] || y.length !== curveSizes[curve])
            throw dataError("The JWK's coordinates are not the curve's size.");
          const point = encoding.concat([new Uint8Array([4]), x, y]);
          checkPoint(curve, point);
          material = { curve: curve, point: point };
          if (type === "private") {
            material.d = keys.jwkMember(keyData, "d");
            if (!keys.bytesEqual(publicPointOf(curve, material.d), point))
              throw dataError("The public key does not match the private key.");
          }
        } else throw notSupported();
        return ecKey(type, curve, material, extractable, usages);
      },
      exportKey: function (format, key) {
        const data = keys.keyRecord(key);
        const material = data.handle;
        const curve = material.curve;
        if (format === "raw" || format === "raw-public") {
          if (data.type !== "public") throw invalidAccess("Only a public key exports as raw.");
          return new Uint8Array(material.point);
        }
        if (format === "spki") {
          if (data.type !== "public") throw invalidAccess("Only a public key exports as spki.");
          return encoding.encodeSpki(encoding.oids.ecPublicKey, encoding.oid(encoding.oids[curve]), material.point);
        }
        if (format === "pkcs8") {
          if (data.type !== "private") throw invalidAccess("Only a private key exports as pkcs8.");
          return encoding.encodePkcs8(encoding.oids.ecPublicKey, encoding.oid(encoding.oids[curve]),
            encoding.encodeEcPrivateKey(material.d, encoding.oids[curve], material.point));
        }
        if (format === "jwk") {
          const size = curveSizes[curve];
          const jwk = { kty: "EC", crv: curve, x: encoding.base64urlEncode(material.point.slice(1, 1 + size)),
            y: encoding.base64urlEncode(material.point.slice(1 + size)) };
          if (data.type === "private") jwk.d = encoding.base64urlEncode(material.d);
          return keys.finishJwk(jwk, key);
        }
        throw notSupported();
      }
    };
    if (name === "ECDSA") {
      algorithm.sign = function (parameters, key, data) {
        if (keys.keyRecord(key).type !== "private") throw invalidAccess("The key is not a private key.");
        const material = handle(key);
        const result = natives.cryptoEcdsaSign(material.curve, parameters.hash.name, material.d, data);
        if (result === null) throw operationError();
        return result;
      };
      algorithm.verify = function (parameters, key, signature, data) {
        if (keys.keyRecord(key).type !== "public") throw invalidAccess("The key is not a public key.");
        const material = handle(key);
        return natives.cryptoEcdsaVerify(material.curve, parameters.hash.name, material.point, signature, data);
      };
    } else {
      algorithm.deriveBits = function (parameters, key, length) {
        const peer = keys.keyRecord(parameters.public);
        if (keys.keyRecord(key).type !== "private") throw invalidAccess("The base key is not a private key.");
        if (peer.type !== "public") throw invalidAccess("The public key is not a public key.");
        if (peer.algorithm.name !== name) throw invalidAccess("The public key is not an " + name + " key.");
        if (peer.handle.curve !== handle(key).curve) throw invalidAccess("The keys' curves differ.");
        return truncateBits(natives.cryptoEcdh(handle(key).curve, handle(key).d, peer.handle.point), length);
      };
    }
    return algorithm;
  }
  // The secret's first length bits (all of it for null).
  function truncateBits(secret, length) {
    if (secret === null) throw operationError();
    if (length === null || length === undefined) return secret;
    if (length > secret.length * 8) throw operationError("The length is more than the secret has.");
    const bytes = secret.slice(0, Math.ceil(length / 8));
    if (length % 8 !== 0) bytes[bytes.length - 1] &= 0xff << (8 - length % 8);
    return bytes;
  }
  for (const name of Object.keys(ecKinds)) algorithms[name] = makeEc(name);

  // ---- Ed25519 and X25519 ----
  const curveKinds = {
    Ed25519: { publicUsages: ["verify"], privateUsages: ["sign"], use: "sig",
      publicOf: function (seed) { return natives.cryptoEd25519Public(seed); } },
    X25519: { publicUsages: [], privateUsages: ["deriveKey", "deriveBits"], use: "enc",
      publicOf: function (secretKey) { return natives.cryptoX25519Public(secretKey); } }
  };
  function makeCurve(name) {
    const kind = curveKinds[name];
    function curveKey(type, material, extractable, usages) {
      return keys.makeKey(type, extractable, { name: name }, usages, material);
    }
    function checkLength(bytes) {
      if (bytes.length !== 32) throw dataError("An " + name + " key is 32 bytes.");
      return bytes;
    }
    const algorithm = {
      generateKey: function (parameters, extractable, usages) {
        keys.checkUsages(usages, kind.publicUsages.concat(kind.privateUsages));
        const d = keys.randomBytes(32);
        const x = kind.publicOf(d);
        return makePair(curveKey("public", { x: x }, true, intersect(usages, kind.publicUsages)),
          curveKey("private", { x: x, d: d }, extractable, intersect(usages, kind.privateUsages)));
      },
      importKey: function (format, keyData, parameters, extractable, usages) {
        let type;
        let material;
        if (format === "raw" || format === "raw-public") {
          type = "public";
          checkTypeUsages(type, usages, kind);
          material = { x: checkLength(keyData) };
        } else if (format === "spki") {
          type = "public";
          checkTypeUsages(type, usages, kind);
          const info = encoding.parseSpki(keyData);
          if (info.algorithm !== encoding.oids[name] || info.parameters !== null) throw dataError("Not an " + name + " key.");
          material = { x: checkLength(info.key) };
        } else if (format === "pkcs8") {
          type = "private";
          checkTypeUsages(type, usages, kind);
          const info = encoding.parsePkcs8(keyData);
          if (info.algorithm !== encoding.oids[name] || info.parameters !== null) throw dataError("Not an " + name + " key.");
          const d = checkLength(encoding.readOctetString(info.key));
          material = { x: kind.publicOf(d), d: d };
        } else if (format === "jwk") {
          type = keyData.d === undefined ? "public" : "private";
          checkTypeUsages(type, usages, kind);
          keys.checkJwk(keyData, "OKP", extractable, usages, kind.use);
          if (keyData.crv !== name) throw dataError("The JWK's crv is not " + name + ".");
          if (name === "Ed25519" && keyData.alg !== undefined && keyData.alg !== "Ed25519" && keyData.alg !== "EdDSA")
            throw dataError("The JWK's alg does not match.");
          material = { x: checkLength(keys.jwkMember(keyData, "x")) };
          if (type === "private") {
            material.d = checkLength(keys.jwkMember(keyData, "d"));
            if (!keys.bytesEqual(kind.publicOf(material.d), material.x))
              throw dataError("The public key does not match the private key.");
          }
        } else throw notSupported();
        return curveKey(type, material, extractable, usages);
      },
      exportKey: function (format, key) {
        const data = keys.keyRecord(key);
        const material = data.handle;
        if (format === "raw" || format === "raw-public") {
          if (data.type !== "public") throw invalidAccess("Only a public key exports as raw.");
          return new Uint8Array(material.x);
        }
        if (format === "spki") {
          if (data.type !== "public") throw invalidAccess("Only a public key exports as spki.");
          return encoding.encodeSpki(encoding.oids[name], null, material.x);
        }
        if (format === "pkcs8") {
          if (data.type !== "private") throw invalidAccess("Only a private key exports as pkcs8.");
          return encoding.encodePkcs8(encoding.oids[name], null, encoding.octetString(material.d));
        }
        if (format === "jwk") {
          const jwk = { kty: "OKP", crv: name, x: encoding.base64urlEncode(material.x) };
          if (name === "Ed25519") jwk.alg = "Ed25519";
          if (data.type === "private") jwk.d = encoding.base64urlEncode(material.d);
          return keys.finishJwk(jwk, key);
        }
        throw notSupported();
      }
    };
    if (name === "Ed25519") {
      algorithm.sign = function (parameters, key, data) {
        if (keys.keyRecord(key).type !== "private") throw invalidAccess("The key is not a private key.");
        return natives.cryptoEd25519Sign(handle(key).d, data);
      };
      algorithm.verify = function (parameters, key, signature, data) {
        if (keys.keyRecord(key).type !== "public") throw invalidAccess("The key is not a public key.");
        return natives.cryptoEd25519Verify(handle(key).x, signature, data);
      };
    } else {
      algorithm.deriveBits = function (parameters, key, length) {
        const peer = keys.keyRecord(parameters.public);
        if (keys.keyRecord(key).type !== "private") throw invalidAccess("The base key is not a private key.");
        if (peer.type !== "public") throw invalidAccess("The public key is not a public key.");
        if (peer.algorithm.name !== name) throw invalidAccess("The public key is not an X25519 key.");
        return truncateBits(natives.cryptoX25519(handle(key).d, peer.handle.x), length);
      };
    }
    return algorithm;
  }
  for (const name of Object.keys(curveKinds)) algorithms[name] = makeCurve(name);
})
