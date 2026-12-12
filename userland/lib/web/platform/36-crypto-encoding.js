// Web Cryptography's key formats (internal.cryptoEncoding): base64url for
// JSON Web Keys, and the DER of SubjectPublicKeyInfo (RFC 5280), PKCS #8
// PrivateKeyInfo (RFC 5208), RSAPublicKey and RSAPrivateKey (RFC 8017),
// ECPrivateKey (RFC 5915) and the CurvePrivateKey of RFC 8410. A
// malformed encoding is a DataError.
(function (natives, global, internal) {
  "use strict";
  function dataError(message) {
    return internal.domException(message || "The key data is not valid.", "DataError");
  }

  const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
  function base64urlEncode(bytes) {
    let text = "";
    let index = 0;
    for (; index + 2 < bytes.length; index += 3) {
      const triple = (bytes[index] << 16) | (bytes[index + 1] << 8) | bytes[index + 2];
      text += alphabet[triple >> 18] + alphabet[(triple >> 12) & 63] + alphabet[(triple >> 6) & 63] +
        alphabet[triple & 63];
    }
    if (bytes.length - index === 1) {
      const single = bytes[index] << 16;
      text += alphabet[single >> 18] + alphabet[(single >> 12) & 63];
    } else if (bytes.length - index === 2) {
      const pair = (bytes[index] << 16) | (bytes[index + 1] << 8);
      text += alphabet[pair >> 18] + alphabet[(pair >> 12) & 63] + alphabet[(pair >> 6) & 63];
    }
    return text;
  }
  // Unpadded base64url (padding is taken too, but nothing after it).
  function base64urlDecode(value) {
    if (typeof value !== "string") throw dataError("A JSON Web Key member is not a string.");
    const text = value.replace(/=+$/, "");
    if (text.length % 4 === 1) throw dataError("A JSON Web Key member is not base64url.");
    const output = new Uint8Array(Math.floor(text.length * 3 / 4));
    let bits = 0;
    let count = 0;
    let written = 0;
    for (let index = 0; index < text.length; index++) {
      const digit = alphabet.indexOf(text[index]);
      if (digit < 0) throw dataError("A JSON Web Key member is not base64url.");
      bits = (bits << 6) | digit;
      count += 6;
      if (count >= 8) {
        count -= 8;
        output[written++] = (bits >> count) & 255;
      }
    }
    return output;
  }

  // ---- DER reading ----
  function readElement(bytes, offset, end) {
    if (offset + 2 > end) throw dataError();
    const tag = bytes[offset];
    let length = bytes[offset + 1];
    let start = offset + 2;
    if (length & 0x80) {
      const count = length & 0x7f;
      if (count === 0 || count > 4 || start + count > end) throw dataError();
      length = 0;
      for (let index = 0; index < count; index++) length = length * 256 + bytes[start + index];
      start += count;
    }
    if (start + length > end) throw dataError();
    return { tag: tag, start: start, end: start + length, bytes: bytes };
  }
  function contents(element) {
    return element.bytes.slice(element.start, element.end);
  }
  // The elements inside a constructed element (a SEQUENCE).
  function children(element, expectedTag) {
    if (expectedTag !== undefined && element.tag !== expectedTag) throw dataError();
    const list = [];
    let offset = element.start;
    while (offset < element.end) {
      const child = readElement(element.bytes, offset, element.end);
      list.push(child);
      offset = child.end;
    }
    return list;
  }
  function readTop(bytes) {
    const element = readElement(bytes, 0, bytes.length);
    if (element.end !== bytes.length) throw dataError();
    return element;
  }
  function expectTag(element, tag) {
    if (element === undefined || element.tag !== tag) throw dataError();
    return element;
  }
  // An INTEGER as unsigned big endian bytes, without leading zeros.
  function readInteger(element) {
    expectTag(element, 0x02);
    let start = element.start;
    if (start === element.end) throw dataError();
    if (element.bytes[start] & 0x80) throw dataError("A negative integer.");
    while (start < element.end - 1 && element.bytes[start] === 0) start++;
    return element.bytes.slice(start, element.end);
  }
  function readOid(element) {
    expectTag(element, 0x06);
    const parts = [];
    let value = 0;
    for (let index = element.start; index < element.end; index++) {
      value = value * 128 + (element.bytes[index] & 0x7f);
      if (!(element.bytes[index] & 0x80)) {
        if (parts.length === 0) {
          const first = value < 80 ? Math.floor(value / 40) : 2;
          parts.push(first, value - first * 40);
        } else parts.push(value);
        value = 0;
      }
    }
    return parts.join(".");
  }
  function readBitString(element) {
    expectTag(element, 0x03);
    if (element.start === element.end || element.bytes[element.start] !== 0) throw dataError();
    return element.bytes.slice(element.start + 1, element.end);
  }

  // ---- DER writing ----
  function concat(parts) {
    let length = 0;
    for (const part of parts) length += part.length;
    const output = new Uint8Array(length);
    let offset = 0;
    for (const part of parts) {
      output.set(part, offset);
      offset += part.length;
    }
    return output;
  }
  function element(tag, body) {
    let header;
    const length = body.length;
    if (length < 0x80) header = [tag, length];
    else if (length < 0x100) header = [tag, 0x81, length];
    else if (length < 0x10000) header = [tag, 0x82, length >> 8, length & 255];
    else header = [tag, 0x83, length >> 16, (length >> 8) & 255, length & 255];
    return concat([new Uint8Array(header), body]);
  }
  function sequence(parts) {
    return element(0x30, concat(parts));
  }
  function integer(bytes) {
    let start = 0;
    while (start < bytes.length - 1 && bytes[start] === 0) start++;
    let body = bytes.slice(start);
    if (body.length === 0) body = new Uint8Array([0]);
    if (body[0] & 0x80) body = concat([new Uint8Array([0]), body]);
    return element(0x02, body);
  }
  function smallInteger(value) {
    return element(0x02, new Uint8Array([value]));
  }
  function oid(dotted) {
    const parts = dotted.split(".").map(Number);
    const body = [parts[0] * 40 + parts[1]];
    for (let index = 2; index < parts.length; index++) {
      let value = parts[index];
      const group = [value & 0x7f];
      value = Math.floor(value / 128);
      while (value > 0) {
        group.unshift((value & 0x7f) | 0x80);
        value = Math.floor(value / 128);
      }
      body.push.apply(body, group);
    }
    return element(0x06, new Uint8Array(body));
  }
  function octetString(bytes) {
    return element(0x04, bytes);
  }
  function bitString(bytes) {
    return element(0x03, concat([new Uint8Array([0]), bytes]));
  }
  const nullElement = new Uint8Array([0x05, 0x00]);

  // ---- key structures ----
  const oids = {
    rsaEncryption: "1.2.840.113549.1.1.1",
    ecPublicKey: "1.2.840.10045.2.1",
    "P-256": "1.2.840.10045.3.1.7",
    "P-384": "1.3.132.0.34",
    "P-521": "1.3.132.0.35",
    Ed25519: "1.3.101.112",
    X25519: "1.3.101.110"
  };
  function algorithmIdentifier(identifier, parameters) {
    return sequence(parameters === null ? [oid(identifier)] : [oid(identifier), parameters]);
  }
  // { algorithm: dotted OID, parameters: element or null, key: bytes }.
  function parseSpki(bytes) {
    const outer = children(readTop(bytes), 0x30);
    if (outer.length !== 2) throw dataError();
    const identifier = children(outer[0], 0x30);
    if (identifier.length < 1 || identifier.length > 2) throw dataError();
    return { algorithm: readOid(identifier[0]), parameters: identifier.length > 1 ? identifier[1] : null,
      key: readBitString(outer[1]) };
  }
  function encodeSpki(identifier, parameters, key) {
    return sequence([algorithmIdentifier(identifier, parameters), bitString(key)]);
  }
  function parsePkcs8(bytes) {
    const outer = children(readTop(bytes), 0x30);
    if (outer.length < 3) throw dataError();
    const version = readInteger(outer[0]);
    if (version.length !== 1 || version[0] > 1) throw dataError();
    const identifier = children(outer[1], 0x30);
    if (identifier.length < 1 || identifier.length > 2) throw dataError();
    return { algorithm: readOid(identifier[0]), parameters: identifier.length > 1 ? identifier[1] : null,
      key: contents(expectTag(outer[2], 0x04)) };
  }
  function encodePkcs8(identifier, parameters, key) {
    return sequence([smallInteger(0), algorithmIdentifier(identifier, parameters), octetString(key)]);
  }

  function parseRsaPublicKey(bytes) {
    const parts = children(readTop(bytes), 0x30);
    if (parts.length !== 2) throw dataError();
    return { n: readInteger(parts[0]), e: readInteger(parts[1]) };
  }
  function encodeRsaPublicKey(key) {
    return sequence([integer(key.n), integer(key.e)]);
  }
  const rsaPrivateFields = ["n", "e", "d", "p", "q", "dp", "dq", "qi"];
  function parseRsaPrivateKey(bytes) {
    const parts = children(readTop(bytes), 0x30);
    if (parts.length !== 9) throw dataError();
    const version = readInteger(parts[0]);
    if (version.length !== 1 || version[0] !== 0) throw dataError();
    const key = {};
    rsaPrivateFields.forEach(function (field, index) { key[field] = readInteger(parts[index + 1]); });
    return key;
  }
  function encodeRsaPrivateKey(key) {
    return sequence([smallInteger(0)].concat(rsaPrivateFields.map(function (field) { return integer(key[field]); })));
  }
  // ECPrivateKey: { d, curve (dotted OID or null), point (or null) }.
  function parseEcPrivateKey(bytes) {
    const parts = children(readTop(bytes), 0x30);
    if (parts.length < 2) throw dataError();
    const version = readInteger(parts[0]);
    if (version.length !== 1 || version[0] !== 1) throw dataError();
    const result = { d: contents(expectTag(parts[1], 0x04)), curve: null, point: null };
    for (let index = 2; index < parts.length; index++) {
      if (parts[index].tag === 0xa0) {
        const inner = children(parts[index]);
        if (inner.length !== 1) throw dataError();
        result.curve = readOid(inner[0]);
      } else if (parts[index].tag === 0xa1) {
        const inner = children(parts[index]);
        if (inner.length !== 1) throw dataError();
        result.point = readBitString(inner[0]);
      } else throw dataError();
    }
    return result;
  }
  function encodeEcPrivateKey(d, point) {
    // The curve is the PrivateKeyInfo's, not repeated here.
    return sequence([smallInteger(1), octetString(d), element(0xa1, bitString(point))]);
  }
  function curveOfOid(dotted) {
    for (const name of ["P-256", "P-384", "P-521"]) if (oids[name] === dotted) return name;
    return null;
  }

  internal.cryptoEncoding = {
    dataError: dataError,
    base64urlEncode: base64urlEncode,
    base64urlDecode: base64urlDecode,
    oids: oids,
    nullElement: nullElement,
    oid: oid,
    readOid: readOid,
    readOctetString: function (bytes) { return contents(expectTag(readTop(bytes), 0x04)); },
    octetString: octetString,
    parseSpki: parseSpki,
    encodeSpki: encodeSpki,
    parsePkcs8: parsePkcs8,
    encodePkcs8: encodePkcs8,
    parseRsaPublicKey: parseRsaPublicKey,
    encodeRsaPublicKey: encodeRsaPublicKey,
    parseRsaPrivateKey: parseRsaPrivateKey,
    encodeRsaPrivateKey: encodeRsaPrivateKey,
    rsaPrivateFields: rsaPrivateFields,
    parseEcPrivateKey: parseEcPrivateKey,
    encodeEcPrivateKey: encodeEcPrivateKey,
    curveOfOid: curveOfOid,
    concat: concat
  };
})
