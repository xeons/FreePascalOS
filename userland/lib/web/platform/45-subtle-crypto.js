// SubtleCrypto (crypto.subtle): encrypt, decrypt, sign, verify, digest,
// generateKey, deriveKey, deriveBits, importKey, exportKey, wrapKey and
// unwrapKey, as the Web Cryptography standard has them, over the
// algorithms of 43-crypto-secret-keys.js and 44-crypto-key-pairs.js. Every
// failure rejects the promise.
(function (natives, global, internal) {
  "use strict";
  const token = internal.token;
  const keys = internal.cryptoKeys;
  const algorithms = internal.cryptoAlgorithms || {};
  const domError = keys.domError;
  const formats = ["raw", "spki", "pkcs8", "jwk", "raw-public", "raw-private", "raw-seed", "raw-secret"];

  function method(name, required, body) {
    return function () {
      try {
        if (this !== subtle) throw new TypeError("Illegal invocation");
        if (arguments.length < required)
          throw new TypeError("Failed to execute '" + name + "' on 'SubtleCrypto': " + required +
            " arguments required, but only " + arguments.length + " present.");
        return Promise.resolve(body.apply(null, arguments));
      } catch (error) {
        return Promise.reject(error);
      }
    };
  }
  function bufferArgument(value, position, name) {
    if (!internal.isBufferSource(value))
      throw new TypeError("Failed to execute '" + name + "' on 'SubtleCrypto': parameter " + position +
        " is not of type '(ArrayBuffer or ArrayBufferView)'.");
    return value;
  }
  // The bytes now (the standard copies them after normalizing the
  // algorithm, whose getters may change or detach them): none when the
  // buffer is detached.
  function copyBytes(value) {
    const buffer = internal.isArrayBuffer(value) ? value : value.buffer;
    if (buffer.detached === true) return new Uint8Array(0);
    try {
      return internal.bufferBytes(value);
    } catch (error) {
      return new Uint8Array(0);
    }
  }
  function keyArgument(value, position, name) {
    if (!keys.isKey(value))
      throw new TypeError("Failed to execute '" + name + "' on 'SubtleCrypto': parameter " + position +
        " is not of type 'CryptoKey'.");
    return keys.keyRecord(value);
  }
  function formatArgument(value) {
    const format = String(value);
    if (formats.indexOf(format) < 0)
      throw new TypeError("The provided value '" + format + "' is not a valid enum value of type KeyFormat.");
    return format;
  }
  function algorithmArgument(value) {
    // (object or DOMString): anything but an object is a string.
    return value !== null && (typeof value === "object" || typeof value === "function") ? value : String(value);
  }
  function arrayBuffer(bytes) {
    return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  }
  // The key's algorithm must be the operation's, and allow the usage.
  function checkKey(record, normalized, usage) {
    if (record.algorithm.name !== normalized.name)
      throw domError("InvalidAccessError", "The key is not of the expected algorithm.");
    if (record.usages.indexOf(usage) < 0)
      throw domError("InvalidAccessError", "The key does not allow " + usage + ".");
  }
  function operation(name, op) {
    const algorithm = algorithms[name];
    if (algorithm === undefined || typeof algorithm[op] !== "function")
      throw domError("NotSupportedError", "The algorithm does not support " + op + ".");
    return algorithm[op].bind(algorithm);
  }
  // A new secret or private key needs a usage.
  function checkNewKeyUsages(result) {
    const key = result !== null && keys.isKey(result) ? result : result.privateKey;
    const record = keys.keyRecord(key);
    if ((record.type === "secret" || record.type === "private") && record.usages.length === 0)
      throw domError("SyntaxError", "Usages cannot be empty when creating a key.");
    return result;
  }
  function importKeyData(format, keyData) {
    if (format === "jwk") return keys.convertJwk(keyData);
    if (!internal.isBufferSource(keyData))
      throw new TypeError("Failed to execute 'importKey' on 'SubtleCrypto': the key data is not a BufferSource.");
    return internal.bufferBytes(keyData);
  }
  function exportKey(format, key) {
    const record = keys.keyRecord(key);
    const exporter = operation(record.algorithm.name, "exportKey");
    if (!record.extractable) throw domError("InvalidAccessError", "The key is not extractable.");
    return exporter(format, key);
  }

  function crypt(direction) {
    return method(direction, 3, function (algorithm, key, data) {
      const identifier = algorithmArgument(algorithm);
      const record = keyArgument(key, 2, direction);
      const bytes = bufferArgument(data, 3, direction);
      const normalized = keys.normalize(identifier, direction);
      const copy = copyBytes(bytes);
      checkKey(record, normalized, direction);
      return arrayBuffer(operation(normalized.name, direction)(normalized, key, copy));
    });
  }

  class SubtleCrypto {
    constructor() {
      if (arguments[0] !== token) internal.illegal();
    }
  }
  const prototype = SubtleCrypto.prototype;
  const methods = {
    encrypt: crypt("encrypt"),
    decrypt: crypt("decrypt"),
    sign: method("sign", 3, function (algorithm, key, data) {
      const identifier = algorithmArgument(algorithm);
      const record = keyArgument(key, 2, "sign");
      const bytes = bufferArgument(data, 3, "sign");
      const normalized = keys.normalize(identifier, "sign");
      const copy = copyBytes(bytes);
      checkKey(record, normalized, "sign");
      return arrayBuffer(operation(normalized.name, "sign")(normalized, key, copy));
    }),
    verify: method("verify", 4, function (algorithm, key, signature, data) {
      const identifier = algorithmArgument(algorithm);
      const record = keyArgument(key, 2, "verify");
      const signatureBytes = bufferArgument(signature, 3, "verify");
      const bytes = bufferArgument(data, 4, "verify");
      const normalized = keys.normalize(identifier, "verify");
      const signatureCopy = copyBytes(signatureBytes);
      const copy = copyBytes(bytes);
      checkKey(record, normalized, "verify");
      return operation(normalized.name, "verify")(normalized, key, signatureCopy, copy);
    }),
    digest: method("digest", 2, function (algorithm, data) {
      const identifier = algorithmArgument(algorithm);
      const bytes = bufferArgument(data, 2, "digest");
      const normalized = keys.normalize(identifier, "digest");
      return arrayBuffer(natives.digest(normalized.name, copyBytes(bytes)));
    }),
    generateKey: method("generateKey", 3, function (algorithm, extractable, keyUsages) {
      const identifier = algorithmArgument(algorithm);
      const usages = keys.convertUsages(keyUsages);
      const normalized = keys.normalize(identifier, "generateKey");
      return checkNewKeyUsages(operation(normalized.name, "generateKey")(normalized, Boolean(extractable), usages));
    }),
    deriveKey: method("deriveKey", 5, function (algorithm, baseKey, derivedKeyType, extractable, keyUsages) {
      const identifier = algorithmArgument(algorithm);
      const record = keyArgument(baseKey, 2, "deriveKey");
      const derivedIdentifier = algorithmArgument(derivedKeyType);
      const usages = keys.convertUsages(keyUsages);
      const normalized = keys.normalize(identifier, "deriveBits");
      const importAlgorithm = keys.normalize(derivedIdentifier, "importKey");
      const lengthAlgorithm = keys.normalize(derivedIdentifier, "get key length");
      checkKey(record, normalized, "deriveKey");
      const length = operation(lengthAlgorithm.name, "getKeyLength")(lengthAlgorithm);
      const secret = operation(normalized.name, "deriveBits")(normalized, baseKey, length);
      return checkNewKeyUsages(operation(importAlgorithm.name, "importKey")("raw", secret, importAlgorithm,
        Boolean(extractable), usages));
    }),
    deriveBits: method("deriveBits", 2, function (algorithm, baseKey, length) {
      const identifier = algorithmArgument(algorithm);
      const record = keyArgument(baseKey, 2, "deriveBits");
      // [EnforceRange] unsigned long? length = null.
      let bits = null;
      if (length !== undefined && length !== null) {
        bits = Number(length);
        if (!Number.isFinite(bits)) throw new TypeError("The length is not a finite number.");
        bits = Math.trunc(bits);
        if (bits < 0 || bits > 4294967295) throw new TypeError("The length is outside the range of unsigned long.");
      }
      const normalized = keys.normalize(identifier, "deriveBits");
      checkKey(record, normalized, "deriveBits");
      return arrayBuffer(operation(normalized.name, "deriveBits")(normalized, baseKey, bits));
    }),
    importKey: method("importKey", 5, function (format, keyData, algorithm, extractable, keyUsages) {
      const keyFormat = formatArgument(format);
      if (keyFormat === "jwk" ? internal.isBufferSource(keyData) : !internal.isBufferSource(keyData))
        throw new TypeError("Failed to execute 'importKey' on 'SubtleCrypto': the key data does not suit the " +
          "format.");
      const data = importKeyData(keyFormat, keyData);
      const identifier = algorithmArgument(algorithm);
      const usages = keys.convertUsages(keyUsages);
      const normalized = keys.normalize(identifier, "importKey");
      return checkNewKeyUsages(operation(normalized.name, "importKey")(keyFormat, data, normalized,
        Boolean(extractable), usages));
    }),
    exportKey: method("exportKey", 2, function (format, key) {
      const keyFormat = formatArgument(format);
      keyArgument(key, 2, "exportKey");
      const result = exportKey(keyFormat, key);
      return keyFormat === "jwk" ? result : arrayBuffer(result);
    }),
    wrapKey: method("wrapKey", 4, function (format, key, wrappingKey, wrapAlgorithm) {
      const keyFormat = formatArgument(format);
      keyArgument(key, 2, "wrapKey");
      const record = keyArgument(wrappingKey, 3, "wrapKey");
      const identifier = algorithmArgument(wrapAlgorithm);
      let normalized;
      let op = "wrapKey";
      try {
        normalized = keys.normalize(identifier, "wrapKey");
      } catch (error) {
        normalized = keys.normalize(identifier, "encrypt");
        op = "encrypt";
      }
      checkKey(record, normalized, "wrapKey");
      let bytes = exportKey(keyFormat, key);
      if (keyFormat === "jwk") bytes = internal.encodeText(JSON.stringify(bytes));
      return arrayBuffer(operation(normalized.name, op)(normalized, wrappingKey, bytes));
    }),
    unwrapKey: method("unwrapKey", 7, function (format, wrappedKey, unwrappingKey, unwrapAlgorithm,
      unwrappedKeyAlgorithm, extractable, keyUsages) {
      const keyFormat = formatArgument(format);
      const wrapped = bufferArgument(wrappedKey, 2, "unwrapKey");
      const record = keyArgument(unwrappingKey, 3, "unwrapKey");
      const identifier = algorithmArgument(unwrapAlgorithm);
      const keyIdentifier = algorithmArgument(unwrappedKeyAlgorithm);
      const usages = keys.convertUsages(keyUsages);
      let normalized;
      let op = "unwrapKey";
      try {
        normalized = keys.normalize(identifier, "unwrapKey");
      } catch (error) {
        normalized = keys.normalize(identifier, "decrypt");
        op = "decrypt";
      }
      const keyAlgorithm = keys.normalize(keyIdentifier, "importKey");
      checkKey(record, normalized, "unwrapKey");
      const bytes = operation(normalized.name, op)(normalized, unwrappingKey, copyBytes(wrapped));
      let data = bytes;
      if (keyFormat === "jwk") {
        let parsed;
        try {
          parsed = JSON.parse(internal.decodeText(bytes));
        } catch (error) {
          throw internal.cryptoEncoding.dataError("The unwrapped key is not JSON.");
        }
        data = keys.convertJwk(parsed);
      }
      return checkNewKeyUsages(operation(keyAlgorithm.name, "importKey")(keyFormat, data, keyAlgorithm,
        Boolean(extractable), usages));
    })
  };
  for (const name of Object.keys(methods)) {
    Object.defineProperty(methods[name], "name", { value: name });
    Object.defineProperty(methods[name], "length", { value: { encrypt: 3, decrypt: 3, sign: 3, verify: 4, digest: 2,
      generateKey: 3, deriveKey: 5, deriveBits: 2, importKey: 5, exportKey: 2, wrapKey: 4, unwrapKey: 7 }[name] });
    Object.defineProperty(prototype, name, { value: methods[name], writable: true, configurable: true,
      enumerable: true });
  }
  internal.finishInterface(SubtleCrypto, "SubtleCrypto");
  let subtle = null;
  internal.subtleCrypto = function () {
    if (subtle === null) subtle = new SubtleCrypto(token);
    return subtle;
  };
})
