// URL Pattern Standard: URLPattern (the constructor from a string or a
// URLPatternInit, test, exec, the component pattern strings,
// hasRegExpGroups). A pattern string is tokenized and parsed into parts
// (fixed text, named or numbered groups with prefix and suffix,
// segment and full wildcards, custom regular expressions, modifiers),
// from which each component's regular expression and canonical pattern
// string are made; values are canonicalized through URL as the
// standard's dummy URLs do. The algorithm names are the standard's.
(function (natives, global, internal) {
  "use strict";
  const URLClass = global.URL;
  const regexpExec = RegExp.prototype.exec;
  const reflectApply = Reflect.apply;
  const components = ["protocol", "username", "password", "hostname", "port", "pathname", "search", "hash"];
  const initMembers = ["baseURL", "hash", "hostname", "password", "pathname", "port", "protocol", "search", "username"];
  const specialSchemes = { "ftp": "21", "file": null, "http": "80", "https": "443", "ws": "80", "wss": "443" };
  const fullWildcardRegexpValue = ".*";
  let regexpFlags = "v";
  try {
    new RegExp("a", "v");
  } catch (error) {
    regexpFlags = "u";
  }

  function fail(message) {
    throw new TypeError("Failed to construct 'URLPattern': " + message);
  }

  // ---- Tokenizing (2.1) ----

  const idStart = /^[$_\p{ID_Start}]$/u;
  const idContinue = /^[$\u200C\u200D\p{ID_Continue}]$/u;
  function isValidNameCodePoint(codePoint, first) {
    return (first ? idStart : idContinue).test(codePoint);
  }
  function isAscii(codePoint) { return codePoint.codePointAt(0) <= 0x7F; }

  function tokenize(input, policy) {
    const chars = Array.from(input);
    const tokens = [];
    let index = 0;
    function addToken(type, nextPosition, valuePosition, valueLength) {
      tokens.push({ type: type, index: index,
        value: chars.slice(valuePosition, valuePosition + valueLength).join("") });
      index = nextPosition;
    }
    function addDefault(type, nextPosition, valuePosition) {
      addToken(type, nextPosition, valuePosition, nextPosition - valuePosition);
    }
    function error(nextPosition, valuePosition) {
      if (policy === "strict") throw new TypeError("Failed to construct 'URLPattern': Invalid pattern '" + input + "'.");
      addDefault("invalid-char", nextPosition, valuePosition);
    }
    while (index < chars.length) {
      const c = chars[index];
      if (c === "*") {
        addDefault("asterisk", index + 1, index);
        continue;
      }
      if (c === "+" || c === "?") {
        addDefault("other-modifier", index + 1, index);
        continue;
      }
      if (c === "\\") {
        if (index === chars.length - 1) {
          error(index + 1, index);
          continue;
        }
        addToken("escaped-char", index + 2, index + 1, 1);
        continue;
      }
      if (c === "{") {
        addDefault("open", index + 1, index);
        continue;
      }
      if (c === "}") {
        addDefault("close", index + 1, index);
        continue;
      }
      if (c === ":") {
        let namePosition = index + 1;
        const nameStart = namePosition;
        while (namePosition < chars.length && isValidNameCodePoint(chars[namePosition], namePosition === nameStart))
          namePosition++;
        if (namePosition <= nameStart) {
          error(nameStart, index);
          continue;
        }
        addToken("name", namePosition, nameStart, namePosition - nameStart);
        continue;
      }
      if (c === "(") {
        let depth = 1;
        let regexpPosition = index + 1;
        const regexpStart = regexpPosition;
        let failed = false;
        while (regexpPosition < chars.length) {
          const current = chars[regexpPosition];
          if (!isAscii(current)) {
            error(regexpStart, index);
            failed = true;
            break;
          }
          if (regexpPosition === regexpStart && current === "?") {
            error(regexpStart, index);
            failed = true;
            break;
          }
          if (current === "\\") {
            if (regexpPosition === chars.length - 1 || !isAscii(chars[regexpPosition + 1])) {
              error(regexpStart, index);
              failed = true;
              break;
            }
            regexpPosition += 2;
            continue;
          }
          if (current === ")") {
            depth--;
            if (depth === 0) {
              regexpPosition++;
              break;
            }
          } else if (current === "(") {
            depth++;
            if (regexpPosition === chars.length - 1 || chars[regexpPosition + 1] !== "?") {
              error(regexpStart, index);
              failed = true;
              break;
            }
          }
          regexpPosition++;
        }
        if (failed) continue;
        if (depth !== 0) {
          error(regexpStart, index);
          continue;
        }
        const regexpLength = regexpPosition - regexpStart - 1;
        if (regexpLength === 0) {
          error(regexpStart, index);
          continue;
        }
        addToken("regexp", regexpPosition, regexpStart, regexpLength);
        continue;
      }
      addDefault("char", index + 1, index);
    }
    addDefault("end", index, index);
    return tokens;
  }

  // ---- Parsing a pattern string (2.2) ----

  function escapeRegexpString(input) {
    return input.replace(/[.+*?^${}()[\]|/\\]/g, "\\$&");
  }
  function escapePatternString(input) {
    return input.replace(/[+*?:{}()\\]/g, "\\$&");
  }
  function segmentWildcardRegexp(options) {
    return "[^" + escapeRegexpString(options.delimiter) + "]+?";
  }
  function modifierString(modifier) {
    return modifier === "zero-or-more" ? "*" : modifier === "optional" ? "?" : modifier === "one-or-more" ? "+" : "";
  }

  function parsePatternString(input, options, encode) {
    const tokens = tokenize(input, "strict");
    const parts = [];
    const wildcard = segmentWildcardRegexp(options);
    let pendingFixedValue = "";
    let index = 0;
    let nextNumericName = 0;
    function tryConsume(type) {
      const token = tokens[index];
      if (token.type !== type) return null;
      index++;
      return token;
    }
    function tryConsumeModifier() {
      return tryConsume("other-modifier") || tryConsume("asterisk");
    }
    function tryConsumeRegexpOrWildcard(nameToken) {
      let token = tryConsume("regexp");
      if (nameToken === null && token === null) token = tryConsume("asterisk");
      return token;
    }
    function consumeRequired(type) {
      const token = tryConsume(type);
      if (token === null) fail("Invalid pattern '" + input + "'.");
      return token;
    }
    function consumeText() {
      let result = "";
      for (;;) {
        const token = tryConsume("char") || tryConsume("escaped-char");
        if (token === null) return result;
        result += token.value;
      }
    }
    function maybeAddPartFromPendingFixedValue() {
      if (pendingFixedValue === "") return;
      const encoded = encode(pendingFixedValue);
      pendingFixedValue = "";
      parts.push({ type: "fixed-text", value: encoded, modifier: "none", name: "", prefix: "", suffix: "" });
    }
    function addPart(prefix, nameToken, regexpOrWildcardToken, suffix, modifierToken) {
      let modifier = "none";
      if (modifierToken !== null)
        modifier = modifierToken.value === "?" ? "optional" : modifierToken.value === "*" ? "zero-or-more" :
          "one-or-more";
      if (nameToken === null && regexpOrWildcardToken === null && modifier === "none") {
        pendingFixedValue += prefix;
        return;
      }
      maybeAddPartFromPendingFixedValue();
      if (nameToken === null && regexpOrWildcardToken === null) {
        if (prefix === "") return;
        parts.push({ type: "fixed-text", value: encode(prefix), modifier: modifier, name: "", prefix: "", suffix: "" });
        return;
      }
      let regexpValue;
      if (regexpOrWildcardToken === null) regexpValue = wildcard;
      else if (regexpOrWildcardToken.type === "asterisk") regexpValue = fullWildcardRegexpValue;
      else regexpValue = regexpOrWildcardToken.value;
      let type = "regexp";
      if (regexpValue === wildcard) {
        type = "segment-wildcard";
        regexpValue = "";
      } else if (regexpValue === fullWildcardRegexpValue) {
        type = "full-wildcard";
        regexpValue = "";
      }
      let name = "";
      if (nameToken !== null) name = nameToken.value;
      else if (regexpOrWildcardToken !== null) name = String(nextNumericName++);
      for (const part of parts)
        if (part.name === name && part.type !== "fixed-text") fail("Duplicate group name '" + name + "'.");
      parts.push({ type: type, value: regexpValue, modifier: modifier, name: name, prefix: encode(prefix),
        suffix: encode(suffix) });
    }
    while (index < tokens.length) {
      const charToken = tryConsume("char");
      let nameToken = tryConsume("name");
      let regexpOrWildcardToken = tryConsumeRegexpOrWildcard(nameToken);
      if (nameToken !== null || regexpOrWildcardToken !== null) {
        let prefix = charToken !== null ? charToken.value : "";
        if (prefix !== "" && prefix !== options.prefix) {
          pendingFixedValue += prefix;
          prefix = "";
        }
        maybeAddPartFromPendingFixedValue();
        addPart(prefix, nameToken, regexpOrWildcardToken, "", tryConsumeModifier());
        continue;
      }
      const fixedToken = charToken || tryConsume("escaped-char");
      if (fixedToken !== null) {
        pendingFixedValue += fixedToken.value;
        continue;
      }
      if (tryConsume("open") !== null) {
        const prefix = consumeText();
        nameToken = tryConsume("name");
        regexpOrWildcardToken = tryConsumeRegexpOrWildcard(nameToken);
        const suffix = consumeText();
        consumeRequired("close");
        addPart(prefix, nameToken, regexpOrWildcardToken, suffix, tryConsumeModifier());
        continue;
      }
      maybeAddPartFromPendingFixedValue();
      consumeRequired("end");
    }
    return parts;
  }

  // ---- Regular expressions and pattern strings (2.3, 2.4) ----

  function generateRegularExpression(parts, options) {
    let result = "^";
    const names = [];
    for (const part of parts) {
      if (part.type === "fixed-text") {
        if (part.modifier === "none") result += escapeRegexpString(part.value);
        else result += "(?:" + escapeRegexpString(part.value) + ")" + modifierString(part.modifier);
        continue;
      }
      names.push(part.name);
      let regexpValue = part.value;
      if (part.type === "segment-wildcard") regexpValue = segmentWildcardRegexp(options);
      else if (part.type === "full-wildcard") regexpValue = fullWildcardRegexpValue;
      if (part.prefix === "" && part.suffix === "") {
        if (part.modifier === "none" || part.modifier === "optional")
          result += "(" + regexpValue + ")" + modifierString(part.modifier);
        else result += "((?:" + regexpValue + ")" + modifierString(part.modifier) + ")";
        continue;
      }
      if (part.modifier === "none" || part.modifier === "optional") {
        result += "(?:" + escapeRegexpString(part.prefix) + "(" + regexpValue + ")" + escapeRegexpString(part.suffix) +
          ")" + modifierString(part.modifier);
        continue;
      }
      result += "(?:" + escapeRegexpString(part.prefix) + "((?:" + regexpValue + ")(?:" +
        escapeRegexpString(part.suffix) + escapeRegexpString(part.prefix) + "(?:" + regexpValue + "))*)" +
        escapeRegexpString(part.suffix) + ")";
      if (part.modifier === "zero-or-more") result += "?";
    }
    return { source: result + "$", names: names };
  }

  function isAsciiDigit(text) { return text.length > 0 && text.charCodeAt(0) >= 0x30 && text.charCodeAt(0) <= 0x39; }
  function firstCodePoint(text) { return Array.from(text)[0]; }
  function lastCodePoint(text) {
    const chars = Array.from(text);
    return chars[chars.length - 1];
  }

  function generatePatternString(parts, options) {
    let result = "";
    for (let index = 0; index < parts.length; index++) {
      const part = parts[index];
      const previousPart = index > 0 ? parts[index - 1] : null;
      const nextPart = index < parts.length - 1 ? parts[index + 1] : null;
      if (part.type === "fixed-text") {
        if (part.modifier === "none") result += escapePatternString(part.value);
        else result += "{" + escapePatternString(part.value) + "}" + modifierString(part.modifier);
        continue;
      }
      const customName = !isAsciiDigit(part.name);
      let needsGrouping = part.suffix !== "" || (part.prefix !== "" && part.prefix !== options.prefix);
      if (!needsGrouping && customName && part.type === "segment-wildcard" && part.modifier === "none" &&
        nextPart !== null && nextPart.prefix === "" && nextPart.suffix === "") {
        if (nextPart.type === "fixed-text")
          needsGrouping = nextPart.value !== "" && isValidNameCodePoint(firstCodePoint(nextPart.value), false);
        else needsGrouping = isAsciiDigit(nextPart.name);
      }
      if (!needsGrouping && part.prefix === "" && previousPart !== null && previousPart.type === "fixed-text" &&
        previousPart.value !== "" && lastCodePoint(previousPart.value) === options.prefix)
        needsGrouping = true;
      if (needsGrouping) result += "{";
      result += escapePatternString(part.prefix);
      if (customName) result += ":" + part.name;
      if (part.type === "regexp") result += "(" + part.value + ")";
      else if (part.type === "segment-wildcard" && !customName) result += "(" + segmentWildcardRegexp(options) + ")";
      else if (part.type === "full-wildcard") {
        if (!customName && (previousPart === null || previousPart.type === "fixed-text" ||
          previousPart.modifier !== "none" || needsGrouping || part.prefix !== ""))
          result += "*";
        else result += "(" + fullWildcardRegexpValue + ")";
      }
      if (part.type === "segment-wildcard" && customName && part.suffix !== "" &&
        isValidNameCodePoint(firstCodePoint(part.suffix), false))
        result += "\\";
      result += escapePatternString(part.suffix);
      if (needsGrouping) result += "}";
      result += modifierString(part.modifier);
    }
    return result;
  }

  // ---- Canonicalization (4.6) through URL ----

  function dummyURL() { return new URLClass("https://dummy.invalid/"); }
  function canonicalizeProtocol(value) {
    if (value === "") return value;
    let url;
    try {
      url = new URLClass(value + "://dummy.invalid/");
    } catch (error) {
      fail("Invalid protocol '" + value + "'.");
    }
    return url.protocol.slice(0, -1);
  }
  function canonicalizeUsername(value) {
    if (value === "") return value;
    const url = dummyURL();
    url.username = value;
    return url.username;
  }
  function canonicalizePassword(value) {
    if (value === "") return value;
    const url = dummyURL();
    url.password = value;
    return url.password;
  }
  function canonicalizeHostname(value) {
    if (value === "") return value;
    // What the host parser stops at ends the hostname, as the hostname
    // state does; forbidden code points before it fail.
    const end = value.search(/[/?#\\]/);
    const host = (end < 0 ? value : value.slice(0, end)).replace(/[\t\n\r]/g, "");
    if (host === "") return "";
    // Forbidden host code points (and %) fail here, where a whole URL
    // would take them as user info or a port.
    if (/[\u0000 #%/:<>?@[\\\]^|]/.test(host)) fail("Invalid hostname '" + value + "'.");
    let url;
    try {
      url = new URLClass("https://" + host + "/");
    } catch (error) {
      fail("Invalid hostname '" + value + "'.");
    }
    return url.hostname;
  }
  function canonicalizeIPv6Hostname(value) {
    let result = "";
    for (const c of Array.from(value)) {
      if (!/^[0-9a-fA-F[\]:]$/.test(c)) fail("Invalid IPv6 hostname '" + value + "'.");
      result += c.toLowerCase();
    }
    return result;
  }
  // The port state with an override: tabs and newlines go, the leading
  // digits are the port (none is a failure), whatever follows ends it.
  function canonicalizePort(value, protocol) {
    if (value === "") return value;
    const digits = /^[0-9]*/.exec(value.replace(/[\t\n\r]/g, ""))[0];
    if (digits === "") fail("Invalid port '" + value + "'.");
    const number = Number(digits);
    if (number > 65535) fail("Invalid port '" + value + "'.");
    if (protocol !== undefined && Object.prototype.hasOwnProperty.call(specialSchemes, protocol) &&
      specialSchemes[protocol] === String(number))
      return "";
    return String(number);
  }
  function canonicalizePathname(value) {
    if (value === "") return value;
    const leadingSlash = value.charAt(0) === "/";
    const url = dummyURL();
    url.pathname = leadingSlash ? value : "/-" + value;
    const result = url.pathname;
    return leadingSlash ? result : result.slice(2);
  }
  function canonicalizeOpaquePathname(value) {
    if (value === "") return value;
    let result = "";
    for (const c of Array.from(value)) {
      const code = c.codePointAt(0);
      if (code < 0x20 || code > 0x7E) result += encodeURIComponent(c);
      else result += c;
    }
    return result;
  }
  function canonicalizeSearch(value) {
    if (value === "") return value;
    const url = dummyURL();
    url.search = "?" + value;
    return url.search.slice(1);
  }
  function canonicalizeHash(value) {
    if (value === "") return value;
    const url = dummyURL();
    url.hash = "#" + value;
    return url.hash.slice(1);
  }

  function isSpecialScheme(protocol) { return Object.prototype.hasOwnProperty.call(specialSchemes, protocol); }

  // ---- URLPatternInit processing (4.5) ----

  function processBaseURLString(input, type) {
    return type === "pattern" ? escapePatternString(input) : input;
  }
  function isAbsolutePathname(input, type) {
    if (input === "") return false;
    if (input.charAt(0) === "/") return true;
    if (type === "url" || input.length < 2) return false;
    return (input.charAt(0) === "\\" || input.charAt(0) === "{") && input.charAt(1) === "/";
  }
  function hasAny(init, names) {
    return names.some(function (name) { return init[name] !== undefined; });
  }
  function hasOpaquePath(url) {
    return !url.pathname.startsWith("/") && url.href.charAt(url.protocol.length) !== "/";
  }

  function processInit(init, type, protocol, username, password, hostname, port, pathname, search, hash) {
    const result = {};
    const given = [protocol, username, password, hostname, port, pathname, search, hash];
    components.forEach(function (name, index) { if (given[index] !== null) result[name] = given[index]; });
    let baseURL = null;
    if (init.baseURL !== undefined) {
      try {
        baseURL = new URLClass(init.baseURL);
      } catch (error) {
        throw new TypeError("Failed to construct 'URLPattern': Invalid base URL '" + init.baseURL + "'.");
      }
      if (init.protocol === undefined) result.protocol = processBaseURLString(baseURL.protocol.slice(0, -1), type);
      if (type !== "pattern" && !hasAny(init, ["protocol", "hostname", "port", "username"]))
        result.username = processBaseURLString(baseURL.username, type);
      if (type !== "pattern" && !hasAny(init, ["protocol", "hostname", "port", "username", "password"]))
        result.password = processBaseURLString(baseURL.password, type);
      if (!hasAny(init, ["protocol", "hostname"])) result.hostname = processBaseURLString(baseURL.hostname, type);
      if (!hasAny(init, ["protocol", "hostname", "port"])) result.port = baseURL.port;
      if (!hasAny(init, ["protocol", "hostname", "port", "pathname"]))
        result.pathname = processBaseURLString(baseURL.pathname, type);
      if (!hasAny(init, ["protocol", "hostname", "port", "pathname", "search"]))
        result.search = processBaseURLString(baseURL.search.slice(1), type);
      if (!hasAny(init, ["protocol", "hostname", "port", "pathname", "search", "hash"]))
        result.hash = processBaseURLString(baseURL.hash.slice(1), type);
    }
    if (init.protocol !== undefined) {
      const stripped = init.protocol.endsWith(":") ? init.protocol.slice(0, -1) : init.protocol;
      result.protocol = type === "pattern" ? stripped : canonicalizeProtocol(stripped);
    }
    if (init.username !== undefined)
      result.username = type === "pattern" ? init.username : canonicalizeUsername(init.username);
    if (init.password !== undefined)
      result.password = type === "pattern" ? init.password : canonicalizePassword(init.password);
    if (init.hostname !== undefined)
      result.hostname = type === "pattern" ? init.hostname : canonicalizeHostname(init.hostname);
    if (init.port !== undefined)
      result.port = type === "pattern" ? init.port : canonicalizePort(init.port, result.protocol);
    if (init.pathname !== undefined) {
      result.pathname = init.pathname;
      if (baseURL !== null && !hasOpaquePath(baseURL) && !isAbsolutePathname(result.pathname, type)) {
        const basePath = processBaseURLString(baseURL.pathname, type);
        const slash = basePath.lastIndexOf("/");
        if (slash >= 0) result.pathname = basePath.slice(0, slash + 1) + result.pathname;
      }
      if (type !== "pattern") {
        if (result.protocol === undefined || result.protocol === "" || isSpecialScheme(result.protocol))
          result.pathname = canonicalizePathname(result.pathname);
        else result.pathname = canonicalizeOpaquePathname(result.pathname);
      }
    }
    if (init.search !== undefined) {
      const stripped = init.search.startsWith("?") ? init.search.slice(1) : init.search;
      result.search = type === "pattern" ? stripped : canonicalizeSearch(stripped);
    }
    if (init.hash !== undefined) {
      const stripped = init.hash.startsWith("#") ? init.hash.slice(1) : init.hash;
      result.hash = type === "pattern" ? stripped : canonicalizeHash(stripped);
    }
    return result;
  }

  // ---- Compiling a component (1.2) ----

  const defaultOptions = { delimiter: "", prefix: "", ignoreCase: false };
  function compileComponent(input, encode, options) {
    const parts = parsePatternString(input, options, encode);
    const generated = generateRegularExpression(parts, options);
    let regexp;
    try {
      regexp = new RegExp(generated.source, options.ignoreCase ? regexpFlags + "i" : regexpFlags);
    } catch (error) {
      fail("Invalid regular expression in '" + input + "'.");
    }
    return { patternString: generatePatternString(parts, options), regexp: regexp, names: generated.names,
      hasRegexpGroups: parts.some(function (part) { return part.type === "regexp"; }) };
  }
  function execComponent(component, input) {
    return reflectApply(regexpExec, component.regexp, [input]);
  }
  function matchesSpecialScheme(component) {
    return Object.keys(specialSchemes).some(function (scheme) { return execComponent(component, scheme) !== null; });
  }

  // ---- Parsing a constructor string (2.5) ----

  function parseConstructorString(input) {
    const chars = Array.from(input);
    const tokens = tokenize(input, "lenient");
    const result = {};
    let componentStart = 0, tokenIndex = 0, tokenIncrement = 1, groupDepth = 0, ipv6Depth = 0;
    let protocolMatchesSpecial = false;
    let state = "init";
    function safeToken(index) { return index < tokens.length ? tokens[index] : tokens[tokens.length - 1]; }
    function isNonSpecialPatternChar(index, value) {
      const token = safeToken(index);
      if (token.value !== value) return false;
      return token.type === "char" || token.type === "escaped-char" || token.type === "invalid-char";
    }
    function isSearchPrefix() {
      if (isNonSpecialPatternChar(tokenIndex, "?")) return true;
      if (tokens[tokenIndex].value !== "?") return false;
      if (tokenIndex - 1 < 0) return true;
      const previous = safeToken(tokenIndex - 1);
      return !(previous.type === "name" || previous.type === "regexp" || previous.type === "close" ||
        previous.type === "asterisk");
    }
    function makeComponentString() {
      const token = tokens[tokenIndex];
      return chars.slice(safeToken(componentStart).index, token.index).join("");
    }
    function rewind() {
      tokenIndex = componentStart;
      tokenIncrement = 0;
    }
    function rewindAndSetState(newState) {
      rewind();
      state = newState;
    }
    function changeState(newState, skip) {
      if (state !== "init" && state !== "authority" && state !== "done") result[state] = makeComponentString();
      if (state !== "init" && newState !== "done") {
        if (["protocol", "authority", "username", "password"].indexOf(state) >= 0 &&
          ["port", "pathname", "search", "hash"].indexOf(newState) >= 0 && result.hostname === undefined)
          result.hostname = "";
        if (["protocol", "authority", "username", "password", "hostname", "port"].indexOf(state) >= 0 &&
          (newState === "search" || newState === "hash") && result.pathname === undefined)
          result.pathname = protocolMatchesSpecial ? "/" : "";
        if (["protocol", "authority", "username", "password", "hostname", "port", "pathname"].indexOf(state) >= 0 &&
          newState === "hash" && result.search === undefined)
          result.search = "";
      }
      state = newState;
      tokenIndex += skip;
      componentStart = tokenIndex;
      tokenIncrement = 0;
    }
    while (tokenIndex < tokens.length) {
      tokenIncrement = 1;
      if (tokens[tokenIndex].type === "end") {
        if (state === "init") {
          rewind();
          if (isNonSpecialPatternChar(tokenIndex, "#")) changeState("hash", 1);
          else if (isSearchPrefix()) changeState("search", 1);
          else changeState("pathname", 0);
          tokenIndex += tokenIncrement;
          continue;
        }
        if (state === "authority") {
          rewindAndSetState("hostname");
          tokenIndex += tokenIncrement;
          continue;
        }
        changeState("done", 0);
        break;
      }
      if (tokens[tokenIndex].type === "open") {
        groupDepth++;
        tokenIndex += tokenIncrement;
        continue;
      }
      if (groupDepth > 0) {
        if (tokens[tokenIndex].type === "close") groupDepth--;
        else {
          tokenIndex += tokenIncrement;
          continue;
        }
      }
      switch (state) {
        case "init":
          if (isNonSpecialPatternChar(tokenIndex, ":")) rewindAndSetState("protocol");
          break;
        case "protocol":
          if (isNonSpecialPatternChar(tokenIndex, ":")) {
            const protocol = compileComponent(makeComponentString(), canonicalizeProtocol, defaultOptions);
            protocolMatchesSpecial = matchesSpecialScheme(protocol);
            let nextState = "pathname", skip = 1;
            if (isNonSpecialPatternChar(tokenIndex + 1, "/") && isNonSpecialPatternChar(tokenIndex + 2, "/")) {
              nextState = "authority";
              skip = 3;
            } else if (protocolMatchesSpecial) nextState = "authority";
            changeState(nextState, skip);
          }
          break;
        case "authority":
          if (isNonSpecialPatternChar(tokenIndex, "@")) rewindAndSetState("username");
          else if (isNonSpecialPatternChar(tokenIndex, "/") || isSearchPrefix() || isNonSpecialPatternChar(tokenIndex, "#"))
            rewindAndSetState("hostname");
          break;
        case "username":
          if (isNonSpecialPatternChar(tokenIndex, ":")) changeState("password", 1);
          else if (isNonSpecialPatternChar(tokenIndex, "@")) changeState("hostname", 1);
          break;
        case "password":
          if (isNonSpecialPatternChar(tokenIndex, "@")) changeState("hostname", 1);
          break;
        case "hostname":
          if (isNonSpecialPatternChar(tokenIndex, "[")) ipv6Depth++;
          else if (isNonSpecialPatternChar(tokenIndex, "]")) ipv6Depth--;
          else if (isNonSpecialPatternChar(tokenIndex, ":") && ipv6Depth === 0) changeState("port", 1);
          else if (isNonSpecialPatternChar(tokenIndex, "/")) changeState("pathname", 0);
          else if (isSearchPrefix()) changeState("search", 1);
          else if (isNonSpecialPatternChar(tokenIndex, "#")) changeState("hash", 1);
          break;
        case "port":
          if (isNonSpecialPatternChar(tokenIndex, "/")) changeState("pathname", 0);
          else if (isSearchPrefix()) changeState("search", 1);
          else if (isNonSpecialPatternChar(tokenIndex, "#")) changeState("hash", 1);
          break;
        case "pathname":
          if (isSearchPrefix()) changeState("search", 1);
          else if (isNonSpecialPatternChar(tokenIndex, "#")) changeState("hash", 1);
          break;
        case "search":
          if (isNonSpecialPatternChar(tokenIndex, "#")) changeState("hash", 1);
          break;
      }
      tokenIndex += tokenIncrement;
    }
    if (result.hostname !== undefined && result.port === undefined) result.port = "";
    return result;
  }

  // ---- URLPattern ----

  function convertInit(value) {
    const init = {};
    for (const name of initMembers) {
      const member = value[name];
      if (member !== undefined) init[name] = String(member);
    }
    return init;
  }
  function isDictionary(value) {
    return value === null || value === undefined || typeof value === "object" || typeof value === "function";
  }
  function isIPv6Hostname(value) {
    return value.startsWith("[") || value.startsWith("{[") || value.startsWith("\\[");
  }

  const patternData = new WeakMap();
  function data(pattern) {
    const record = patternData.get(pattern);
    if (record === undefined) throw new TypeError("Illegal invocation");
    return record;
  }

  class URLPattern {
    constructor(input, baseURL, options) {
      let base = baseURL;
      let settings = options;
      if (arguments.length < 2 || isDictionary(baseURL)) {
        settings = baseURL;
        base = undefined;
      } else base = String(baseURL);
      const ignoreCase = isDictionary(settings) && settings !== null && settings !== undefined ?
        Boolean(settings.ignoreCase) : false;
      let init;
      if (input === undefined || input === null || typeof input === "object" || typeof input === "function") {
        if (base !== undefined) fail("A base URL is not allowed with a URLPatternInit.");
        init = input === undefined || input === null ? {} : convertInit(input);
      } else {
        init = parseConstructorString(String(input));
        if (base === undefined && init.protocol === undefined)
          fail("Relative constructor string '" + String(input) + "' must have a base URL.");
        if (base !== undefined) init.baseURL = base;
      }
      const processed = processInit(init, "pattern", null, null, null, null, null, null, null, null);
      for (const name of components) if (processed[name] === undefined) processed[name] = "*";
      if (isSpecialScheme(processed.protocol) && specialSchemes[processed.protocol] === processed.port)
        processed.port = "";
      const compileOptions = { delimiter: "", prefix: "", ignoreCase: ignoreCase };
      const record = {};
      record.protocol = compileComponent(processed.protocol, canonicalizeProtocol, compileOptions);
      record.username = compileComponent(processed.username, canonicalizeUsername, compileOptions);
      record.password = compileComponent(processed.password, canonicalizePassword, compileOptions);
      record.hostname = compileComponent(processed.hostname,
        isIPv6Hostname(processed.hostname) ? canonicalizeIPv6Hostname : canonicalizeHostname,
        { delimiter: ".", prefix: "", ignoreCase: ignoreCase });
      record.port = compileComponent(processed.port, function (value) { return canonicalizePort(value); }, compileOptions);
      if (matchesSpecialScheme(record.protocol))
        record.pathname = compileComponent(processed.pathname, canonicalizePathname,
          { delimiter: "/", prefix: "/", ignoreCase: ignoreCase });
      else record.pathname = compileComponent(processed.pathname, canonicalizeOpaquePathname, compileOptions);
      record.search = compileComponent(processed.search, canonicalizeSearch, compileOptions);
      record.hash = compileComponent(processed.hash, canonicalizeHash, compileOptions);
      patternData.set(this, record);
    }
    test(input, baseURL) {
      data(this);
      return match(this, input === undefined ? {} : input, baseURL, arguments.length >= 2) !== null;
    }
    exec(input, baseURL) {
      data(this);
      return match(this, input === undefined ? {} : input, baseURL, arguments.length >= 2);
    }
    get protocol() { return data(this).protocol.patternString; }
    get username() { return data(this).username.patternString; }
    get password() { return data(this).password.patternString; }
    get hostname() { return data(this).hostname.patternString; }
    get port() { return data(this).port.patternString; }
    get pathname() { return data(this).pathname.patternString; }
    get search() { return data(this).search.patternString; }
    get hash() { return data(this).hash.patternString; }
    get hasRegExpGroups() {
      const record = data(this);
      return components.some(function (name) { return record[name].hasRegexpGroups; });
    }
  }

  // URLPattern "match" (1.3): null when any component fails to match.
  function match(pattern, input, baseURLString, hasBase) {
    const record = data(pattern);
    let values;
    const inputs = [input];
    if (typeof input === "object" || typeof input === "function") {
      if (hasBase && baseURLString !== undefined) throw new TypeError("Failed to execute 'exec' on 'URLPattern': " +
        "A base URL is not allowed with a URLPatternInit.");
      const init = input === null ? {} : convertInit(input);
      try {
        values = processInit(init, "url", "", "", "", "", "", "", "", "");
      } catch (error) {
        return null;
      }
    } else {
      let url;
      try {
        if (hasBase && baseURLString !== undefined) {
          const base = String(baseURLString);
          inputs.push(base);
          url = new URLClass(String(input), base);
        } else url = new URLClass(String(input));
      } catch (error) {
        return null;
      }
      values = { protocol: url.protocol.slice(0, -1), username: url.username, password: url.password,
        hostname: url.hostname, port: url.port, pathname: url.pathname, search: url.search.slice(1),
        hash: url.hash.slice(1) };
    }
    const result = { inputs: inputs };
    for (const name of components) {
      const value = values[name] === undefined ? "" : values[name];
      const component = record[name];
      const exec = execComponent(component, value);
      if (exec === null) return null;
      const groups = {};
      component.names.forEach(function (groupName, index) { groups[groupName] = exec[index + 1]; });
      result[name] = { input: value, groups: groups };
    }
    return result;
  }

  internal.finishInterface(URLPattern, "URLPattern");
})
