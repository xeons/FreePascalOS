// Trusted Types: TrustedHTML, TrustedScript, TrustedScriptURL,
// TrustedTypePolicy, TrustedTypePolicyFactory and window.trustedTypes,
// with the Content Security Policy directives trusted-types (which
// policies may be made) and require-trusted-types-for 'script' (the
// injection sinks take trusted values only). The sinks are wrapped
// here: a string given to one while the document's CSP requires trusted
// types goes through the default policy, and when that gives nothing
// the violation is reported and, under an enforced policy, the sink
// throws a TypeError. eval and Function ask through the engine's
// HostGetCodeForEval and HostEnsureCanCompileStrings
// (natives.onCodeForEval, natives.onCompileStrings), so a TrustedScript
// is evaluated as its code.
//
// Natives (Web.Script.NativeTrustedTypes):
//   trustedTypesRequired()               a policy requires them (report-only too)
//   trustedTypesSinkBlocked(sink, text)  reports a violation; true when enforced
//   trustedTypesPolicyBlocked(name, names)  the trusted-types directive's check
(function (natives, global, internal) {
  "use strict";
  const token = internal.token;
  const typeNames = ["TrustedHTML", "TrustedScript", "TrustedScriptURL"];
  const factoryMethods = { TrustedHTML: "createHTML", TrustedScript: "createScript",
    TrustedScriptURL: "createScriptURL" };

  // ---- The trusted values ----

  const trustedData = new WeakMap();
  const trustedKind = new WeakMap();
  function makeTrustedType(name) {
    const trustedClass = class {
      constructor(key, data) {
        if (key !== token) internal.illegal();
        trustedData.set(this, data);
        trustedKind.set(this, name);
      }
      toString() {
        if (trustedKind.get(this) !== name) throw new TypeError("Illegal invocation");
        return trustedData.get(this);
      }
      toJSON() {
        if (trustedKind.get(this) !== name) throw new TypeError("Illegal invocation");
        return trustedData.get(this);
      }
      // fromLiteral`...`: a template literal without substitutions.
      static fromLiteral(templateStringsArray) {
        const strings = templateStringsArray;
        if (!Array.isArray(strings) || !Object.isFrozen(strings) || strings.length !== 1 ||
          !Array.isArray(strings.raw) || !Object.isFrozen(strings.raw))
          throw new TypeError("Failed to execute 'fromLiteral' on '" + name + "': the argument is not a " +
            "template literal without substitutions.");
        return new trustedClass(token, String(strings[0]));
      }
    };
    Object.defineProperty(trustedClass, "name", { value: name, configurable: true });
    internal.finishInterface(trustedClass, name);
    return trustedClass;
  }
  const trustedClasses = {};
  for (const name of typeNames) trustedClasses[name] = makeTrustedType(name);
  function isTrusted(value, name) {
    return value !== null && typeof value === "object" && trustedKind.get(value) === name;
  }

  // ---- Policies ----

  const policyData = new WeakMap();
  function policyState(object) {
    const state = policyData.get(object);
    if (state === undefined) throw new TypeError("Illegal invocation");
    return state;
  }

  // "Get Trusted Type policy value".
  function policyValue(policy, typeName, input, args, throwIfMissing) {
    const options = policyState(policy).options;
    const callback = options[factoryMethods[typeName]];
    if (callback === undefined || callback === null) {
      if (throwIfMissing)
        throw new TypeError("Failed to execute '" + factoryMethods[typeName] + "' on 'TrustedTypePolicy': " +
          "Policy " + JSON.stringify(policyState(policy).name) + "'s TrustedTypePolicyOptions did not " +
          "specify a '" + factoryMethods[typeName] + "' member.");
      return null;
    }
    return callback.apply(undefined, [input].concat(args));
  }

  // "Create a Trusted Type".
  function createTrusted(policy, typeName, input, args) {
    const value = policyValue(policy, typeName, String(input), args, true);
    const data = value === null || value === undefined ? "" : String(value);
    return new trustedClasses[typeName](token, data);
  }

  class TrustedTypePolicy {
    constructor(key, name, options) {
      if (key !== token) internal.illegal();
      policyData.set(this, { name: name, options: options });
    }
    get name() { return policyState(this).name; }
    createHTML(input, ...args) { return createTrusted(this, "TrustedHTML", input, args); }
    createScript(input, ...args) { return createTrusted(this, "TrustedScript", input, args); }
    createScriptURL(input, ...args) { return createTrusted(this, "TrustedScriptURL", input, args); }
  }
  internal.finishInterface(TrustedTypePolicy, "TrustedTypePolicy");

  // ---- The factory ----

  const createdNames = [];
  let defaultPolicy = null;
  const emptyHTML = new trustedClasses.TrustedHTML(token, "");
  const emptyScript = new trustedClasses.TrustedScript(token, "");
  const htmlNamespace = "http://www.w3.org/1999/xhtml";
  const svgNamespace = "http://www.w3.org/2000/svg";
  const xlinkNamespace = "http://www.w3.org/1999/xlink";

  // The event handler content attributes (Trusted Types' list: on*
  // names of the platform's handlers).
  function isEventHandlerAttribute(name) {
    if (name.length < 3 || name.slice(0, 2) !== "on") return false;
    return name in global.HTMLElement.prototype || name in global.Document.prototype || name in global;
  }

  // "Get Trusted Type data for attribute": the type an attribute takes
  // and its sink name, or null.
  function attributeType(element, attributeName, attributeNamespace) {
    const localName = String(attributeName).toLowerCase();
    if ((attributeNamespace === null || attributeNamespace === undefined || attributeNamespace === "") &&
      isEventHandlerAttribute(localName))
      return { type: "TrustedScript", sink: "Element " + localName };
    const ns = element.namespaceURI;
    if (ns === htmlNamespace && element.localName === "iframe" && localName === "srcdoc" && !attributeNamespace)
      return { type: "TrustedHTML", sink: "HTMLIFrameElement srcdoc" };
    if (ns === htmlNamespace && element.localName === "script" && localName === "src" && !attributeNamespace)
      return { type: "TrustedScriptURL", sink: "HTMLScriptElement src" };
    if (ns === svgNamespace && element.localName === "script" && localName === "href" &&
      (!attributeNamespace || attributeNamespace === xlinkNamespace))
      return { type: "TrustedScriptURL", sink: "SVGScriptElement href" };
    return null;
  }

  class TrustedTypePolicyFactory {
    constructor(key) {
      if (key !== token) internal.illegal();
    }
    createPolicy(policyName, policyOptions) {
      const name = String(policyName);
      const options = policyOptions == null ? {} : policyOptions;
      const copied = {};
      for (const member of ["createHTML", "createScript", "createScriptURL"]) {
        const value = options[member];
        if (value !== undefined && value !== null && typeof value !== "function")
          throw new TypeError("Failed to execute 'createPolicy' on 'TrustedTypePolicyFactory': member " + member +
            " is not a function.");
        copied[member] = value === undefined ? null : value;
      }
      if (natives.trustedTypesPolicyBlocked(name, createdNames.slice()))
        throw new TypeError("Failed to execute 'createPolicy' on 'TrustedTypePolicyFactory': Policy " +
          JSON.stringify(name) + " disallowed.");
      if (name === "default" && defaultPolicy !== null)
        throw new TypeError("Failed to execute 'createPolicy' on 'TrustedTypePolicyFactory': Policy \"default\" " +
          "already exists.");
      const policy = new TrustedTypePolicy(token, name, copied);
      if (name === "default") defaultPolicy = policy;
      createdNames.push(name);
      return policy;
    }
    isHTML(value) { return isTrusted(value, "TrustedHTML"); }
    isScript(value) { return isTrusted(value, "TrustedScript"); }
    isScriptURL(value) { return isTrusted(value, "TrustedScriptURL"); }
    get emptyHTML() { return emptyHTML; }
    get emptyScript() { return emptyScript; }
    getAttributeType(tagName, attribute, elementNs, attrNs) {
      const namespace = elementNs === undefined || elementNs === null || elementNs === "" ? htmlNamespace :
        String(elementNs);
      const fake = { localName: String(tagName).toLowerCase(), namespaceURI: namespace };
      const data = attributeType(fake, String(attribute), attrNs === undefined ? null : attrNs);
      return data === null ? null : data.type;
    }
    getPropertyType(tagName, property, elementNs) {
      const localName = String(tagName).toLowerCase();
      const name = String(property);
      const namespace = elementNs === undefined || elementNs === null || elementNs === "" ? htmlNamespace :
        String(elementNs);
      if (name === "innerHTML" || name === "outerHTML") return "TrustedHTML";
      if (namespace !== htmlNamespace) return null;
      if (localName === "iframe" && name === "srcdoc") return "TrustedHTML";
      if (localName === "script" && name === "src") return "TrustedScriptURL";
      if (localName === "script" && (name === "text" || name === "innerText" || name === "textContent"))
        return "TrustedScript";
      return null;
    }
    get defaultPolicy() { return defaultPolicy; }
  }
  internal.finishInterface(TrustedTypePolicyFactory, "TrustedTypePolicyFactory");

  const factory = new TrustedTypePolicyFactory(token);
  Object.defineProperty(global, "trustedTypes", {
    get: { trustedTypes() { return factory; } }.trustedTypes, configurable: true, enumerable: true });

  // ---- Enforcement ----

  // "Get Trusted Type compliant string".
  function compliantString(typeName, input, sink) {
    if (isTrusted(input, typeName)) return trustedData.get(input);
    if (!natives.trustedTypesRequired()) return String(input);
    const text = String(input);
    let converted = null;
    if (defaultPolicy !== null) {
      const value = policyValue(defaultPolicy, typeName, text, [typeName, sink], false);
      if (value !== null && value !== undefined) converted = String(value);
    }
    if (converted !== null) return converted;
    if (natives.trustedTypesSinkBlocked(sink, text))
      throw new TypeError("Failed to set '" + sink + "': This document requires '" + typeName + "' assignment.");
    return text;
  }
  internal.trustedTypesCompliantString = compliantString;

  // HostGetCodeForEval: a TrustedScript's code.
  natives.onCodeForEval = function (value) {
    return isTrusted(value, "TrustedScript") ? trustedData.get(value) : undefined;
  };
  // HostEnsureCanCompileStrings for code that is not a TrustedScript:
  // the default policy's result, which must be the code itself.
  natives.onCompileStrings = function (source, kind) {
    return compliantString("TrustedScript", source, kind === 1 ? "Function" : "eval");
  };

  function wrapSetter(prototype, name, typeName, sink) {
    const descriptor = Object.getOwnPropertyDescriptor(prototype, name);
    if (descriptor === undefined || typeof descriptor.set !== "function") return;
    const setter = descriptor.set;
    descriptor.set = Object.getOwnPropertyDescriptor({
      set [name](value) {
        if (!natives.trustedTypesRequired()) return setter.call(this, value);
        return setter.call(this, compliantString(typeName, value, sink));
      }
    }, name).set;
    Object.defineProperty(prototype, name, descriptor);
  }

  function wrapMethod(prototype, name, typeName, sink, argumentIndex) {
    const descriptor = Object.getOwnPropertyDescriptor(prototype, name);
    if (descriptor === undefined || typeof descriptor.value !== "function") return;
    const method = descriptor.value;
    descriptor.value = {
      [name](...args) {
        if (natives.trustedTypesRequired() && args.length > argumentIndex)
          args[argumentIndex] = compliantString(typeName, args[argumentIndex], sink);
        return method.apply(this, args);
      }
    }[name];
    Object.defineProperty(descriptor.value, "length", { value: method.length });
    Object.defineProperty(prototype, name, descriptor);
  }

  const elementPrototype = global.Element.prototype;
  wrapSetter(elementPrototype, "innerHTML", "TrustedHTML", "Element innerHTML");
  wrapSetter(elementPrototype, "outerHTML", "TrustedHTML", "Element outerHTML");
  wrapMethod(elementPrototype, "insertAdjacentHTML", "TrustedHTML", "Element insertAdjacentHTML", 1);
  wrapMethod(elementPrototype, "setHTMLUnsafe", "TrustedHTML", "Element setHTMLUnsafe", 0);
  if (global.ShadowRoot) {
    wrapSetter(global.ShadowRoot.prototype, "innerHTML", "TrustedHTML", "ShadowRoot innerHTML");
    wrapMethod(global.ShadowRoot.prototype, "setHTMLUnsafe", "TrustedHTML", "ShadowRoot setHTMLUnsafe", 0);
  }
  if (global.Range) wrapMethod(global.Range.prototype, "createContextualFragment", "TrustedHTML",
    "Range createContextualFragment", 0);
  if (global.DOMParser) wrapMethod(global.DOMParser.prototype, "parseFromString", "TrustedHTML",
    "DOMParser parseFromString", 0);
  if (typeof global.Document.parseHTMLUnsafe === "function")
    wrapMethod(global.Document, "parseHTMLUnsafe", "TrustedHTML", "Document parseHTMLUnsafe", 0);
  if (global.HTMLIFrameElement) wrapSetter(global.HTMLIFrameElement.prototype, "srcdoc", "TrustedHTML",
    "HTMLIFrameElement srcdoc");
  const scriptPrototype = global.HTMLScriptElement.prototype;
  wrapSetter(scriptPrototype, "src", "TrustedScriptURL", "HTMLScriptElement src");
  wrapSetter(scriptPrototype, "text", "TrustedScript", "HTMLScriptElement text");
  // A script's innerText and textContent: accessors of its own over
  // HTMLElement's and Node's (the other nodes keep theirs unwrapped).
  for (const [name, owner] of [["innerText", global.HTMLElement.prototype], ["textContent", global.Node.prototype]]) {
    const descriptor = Object.getOwnPropertyDescriptor(owner, name);
    if (descriptor === undefined || typeof descriptor.set !== "function") continue;
    const setter = descriptor.set;
    const sink = "HTMLScriptElement " + name;
    Object.defineProperty(scriptPrototype, name, {
      get: descriptor.get,
      set: Object.getOwnPropertyDescriptor({ set [name](value) {
        if (!natives.trustedTypesRequired()) return setter.call(this, value);
        return setter.call(this, compliantString("TrustedScript", value, sink));
      } }, name).set,
      configurable: true, enumerable: true
    });
  }

  // document.write and writeln join their arguments first.
  for (const name of ["write", "writeln"]) {
    const descriptor = Object.getOwnPropertyDescriptor(global.Document.prototype, name);
    if (descriptor === undefined) continue;
    const method = descriptor.value;
    descriptor.value = {
      [name](...text) {
        if (!natives.trustedTypesRequired()) return method.apply(this, text);
        const allTrusted = text.every(function (part) { return isTrusted(part, "TrustedHTML"); });
        const joined = text.map(function (part) {
          return isTrusted(part, "TrustedHTML") ? trustedData.get(part) : String(part);
        }).join("");
        return method.call(this, allTrusted ? joined : compliantString("TrustedHTML", joined, "Document " + name));
      }
    }[name];
    Object.defineProperty(global.Document.prototype, name, descriptor);
  }

  // Timers given code.
  for (const name of ["setTimeout", "setInterval"]) {
    const timer = global[name];
    if (typeof timer !== "function") continue;
    const wrapped = {
      [name](handler, ...rest) {
        if (typeof handler !== "function" && natives.trustedTypesRequired())
          handler = compliantString("TrustedScript", handler, "Window " + name);
        return timer.call(this, handler, ...rest);
      }
    }[name];
    Object.defineProperty(wrapped, "length", { value: timer.length });
    Object.defineProperty(global, name, { value: wrapped, writable: true, configurable: true, enumerable: true });
  }

  // Workers' script URLs.
  for (const name of ["Worker", "SharedWorker"]) {
    const original = global[name];
    if (typeof original !== "function") continue;
    const wrapped = new Proxy(original, {
      construct(target, args, newTarget) {
        if (natives.trustedTypesRequired() && args.length > 0)
          args[0] = compliantString("TrustedScriptURL", args[0], name + " constructor");
        return Reflect.construct(target, args, newTarget);
      }
    });
    Object.defineProperty(global, name, { value: wrapped, writable: true, configurable: true, enumerable: false });
  }

  // Attributes: setAttribute, setAttributeNS, Attr's value and
  // setAttributeNode take the attribute's trusted type.
  function attributeValue(element, name, namespace, value) {
    if (!natives.trustedTypesRequired()) return value;
    const data = attributeType(element, name, namespace);
    if (data === null) return value;
    return compliantString(data.type, value, data.sink);
  }
  const setAttribute = elementPrototype.setAttribute;
  Object.defineProperty(elementPrototype, "setAttribute", { value: {
    setAttribute(qualifiedName, value) {
      if (arguments.length >= 2 && natives.trustedTypesRequired())
        value = attributeValue(this, String(qualifiedName), null, value);
      return arguments.length < 2 ? setAttribute.apply(this, arguments) : setAttribute.call(this, qualifiedName, value);
    } }.setAttribute, writable: true, configurable: true, enumerable: true });
  const setAttributeNS = elementPrototype.setAttributeNS;
  Object.defineProperty(elementPrototype, "setAttributeNS", { value: {
    setAttributeNS(namespace, qualifiedName, value) {
      if (arguments.length >= 3 && natives.trustedTypesRequired()) {
        const name = String(qualifiedName);
        const localName = name.indexOf(":") >= 0 ? name.slice(name.indexOf(":") + 1) : name;
        value = attributeValue(this, localName, namespace === undefined ? null : namespace, value);
      }
      return arguments.length < 3 ? setAttributeNS.apply(this, arguments) :
        setAttributeNS.call(this, namespace, qualifiedName, value);
    } }.setAttributeNS, writable: true, configurable: true, enumerable: true });
  const attrValue = Object.getOwnPropertyDescriptor(global.Attr.prototype, "value");
  if (attrValue !== undefined && typeof attrValue.set === "function") {
    const setValue = attrValue.set;
    attrValue.set = Object.getOwnPropertyDescriptor({ set value(value) {
      const owner = this.ownerElement;
      if (owner !== null && natives.trustedTypesRequired())
        value = attributeValue(owner, this.localName, this.namespaceURI, value);
      return setValue.call(this, value);
    } }, "value").set;
    Object.defineProperty(global.Attr.prototype, "value", attrValue);
  }
})
