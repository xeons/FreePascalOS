// DOM Level 3 XPath as browsers keep it: document.evaluate,
// document.createExpression, createNSResolver, XPathEvaluator,
// XPathExpression and XPathResult with its ten result types. The
// expression runs in libweb's XPath 1.0 (natives.xpathEvaluate, see
// Web.Script.NativeXPath); prefixes are not resolved (names match by
// their local part), so a namespace resolver is taken and not asked.
// Iterators are snapshots too: changing the document does not
// invalidate them.
(function (natives, global, internal) {
  "use strict";
  if (typeof global.Document !== "function" || typeof natives.xpathEvaluate !== "function") return;
  const token = internal.token;
  const state = new WeakMap();
  const ANY_TYPE = 0, NUMBER_TYPE = 1, STRING_TYPE = 2, BOOLEAN_TYPE = 3, UNORDERED_NODE_ITERATOR_TYPE = 4,
    ORDERED_NODE_ITERATOR_TYPE = 5, UNORDERED_NODE_SNAPSHOT_TYPE = 6, ORDERED_NODE_SNAPSHOT_TYPE = 7,
    ANY_UNORDERED_NODE_TYPE = 8, FIRST_ORDERED_NODE_TYPE = 9;
  const TYPE_NAMES = ["ANY_TYPE", "NUMBER_TYPE", "STRING_TYPE", "BOOLEAN_TYPE", "UNORDERED_NODE_ITERATOR_TYPE",
    "ORDERED_NODE_ITERATOR_TYPE", "UNORDERED_NODE_SNAPSHOT_TYPE", "ORDERED_NODE_SNAPSHOT_TYPE",
    "ANY_UNORDERED_NODE_TYPE", "FIRST_ORDERED_NODE_TYPE"];

  function typeError(message) {
    return internal.domException(message, "TypeError");
  }

  // [kind, value] from the native into the value of the asked type.
  function run(expression, contextNode, type) {
    if (!(contextNode instanceof global.Node)) throw new TypeError("parameter 2 is not of type 'Node'");
    const answer = natives.xpathEvaluate(String(expression), contextNode);
    if (answer[0] === -1) throw internal.domException(answer[1], "SyntaxError");
    let kind = answer[0], value = answer[1];
    if (kind === 0) {
      value = value.map(item => Array.isArray(item) ? item[0].getAttributeNode(item[1]) : item);
    }
    type = type === undefined ? ANY_TYPE : (type >>> 0) & 0xFFFF;
    if (type > FIRST_ORDERED_NODE_TYPE) throw internal.domException("The result type is not known.", "NotSupportedError");
    if (type === ANY_TYPE) {
      type = [UNORDERED_NODE_ITERATOR_TYPE, NUMBER_TYPE, STRING_TYPE, BOOLEAN_TYPE][kind];
    } else if (type >= UNORDERED_NODE_ITERATOR_TYPE) {
      if (kind !== 0) throw typeError("The value of the expression is not a node-set.");
    } else if (kind === 0) {
      // A node-set as a number, string or boolean.
      const text = value.length > 0 ? value[0].textContent || value[0].nodeValue || "" : "";
      if (type === BOOLEAN_TYPE) value = value.length > 0;
      else if (type === STRING_TYPE) value = text;
      else value = text.trim() === "" ? NaN : Number(text.trim());
    } else if (type === NUMBER_TYPE) {
      value = kind === 2 ? (value.trim() === "" ? NaN : Number(value.trim())) : Number(value);
    } else if (type === STRING_TYPE) {
      value = String(value);
    } else {
      value = kind === 2 ? value.length > 0 : kind === 1 ? !(value === 0 || Number.isNaN(value)) : value;
    }
    return new XPathResult(token, { type: type, value: value, next: 0 });
  }

  class XPathResult {
    constructor(key, data) {
      if (key !== token) internal.illegal();
      state.set(this, data);
    }
    get resultType() { return state.get(this).type; }
    get numberValue() {
      const data = state.get(this);
      if (data.type !== NUMBER_TYPE) throw typeError("The result is not a number.");
      return data.value;
    }
    get stringValue() {
      const data = state.get(this);
      if (data.type !== STRING_TYPE) throw typeError("The result is not a string.");
      return data.value;
    }
    get booleanValue() {
      const data = state.get(this);
      if (data.type !== BOOLEAN_TYPE) throw typeError("The result is not a boolean.");
      return data.value;
    }
    get singleNodeValue() {
      const data = state.get(this);
      if (data.type !== ANY_UNORDERED_NODE_TYPE && data.type !== FIRST_ORDERED_NODE_TYPE) {
        throw typeError("The result is not a single node.");
      }
      return data.value.length > 0 ? data.value[0] : null;
    }
    get invalidIteratorState() { return false; }
    get snapshotLength() {
      const data = state.get(this);
      if (data.type !== UNORDERED_NODE_SNAPSHOT_TYPE && data.type !== ORDERED_NODE_SNAPSHOT_TYPE) {
        throw typeError("The result is not a snapshot.");
      }
      return data.value.length;
    }
    iterateNext() {
      const data = state.get(this);
      if (data.type !== UNORDERED_NODE_ITERATOR_TYPE && data.type !== ORDERED_NODE_ITERATOR_TYPE) {
        throw typeError("The result is not an iterator.");
      }
      return data.next < data.value.length ? data.value[data.next++] : null;
    }
    snapshotItem(index) {
      const data = state.get(this);
      if (data.type !== UNORDERED_NODE_SNAPSHOT_TYPE && data.type !== ORDERED_NODE_SNAPSHOT_TYPE) {
        throw typeError("The result is not a snapshot.");
      }
      index = Number(index);
      return index >= 0 && index < data.value.length ? data.value[Math.floor(index)] : null;
    }
  }

  class XPathExpression {
    constructor(key, text) {
      if (key !== token) internal.illegal();
      state.set(this, text);
    }
    evaluate(contextNode, type, result) {
      return run(state.get(this), contextNode, type);
    }
  }

  function createExpression(expression, resolver) {
    // Compiled now so that a bad expression throws here.
    const text = String(expression);
    const answer = natives.xpathEvaluate(text, global.document || new global.Document());
    if (answer[0] === -1) throw internal.domException(answer[1], "SyntaxError");
    return new XPathExpression(token, text);
  }
  function createNSResolver(node) { return node; }
  function evaluate(expression, contextNode, resolver, type, result) {
    return run(expression, contextNode, type);
  }

  class XPathEvaluator {
    createExpression(expression, resolver) { return createExpression(expression, resolver); }
    createNSResolver(node) { return createNSResolver(node); }
    evaluate(expression, contextNode, resolver, type, result) { return run(expression, contextNode, type); }
  }

  for (let index = 0; index < TYPE_NAMES.length; index++) {
    Object.defineProperty(XPathResult, TYPE_NAMES[index], { value: index, enumerable: true });
    Object.defineProperty(XPathResult.prototype, TYPE_NAMES[index], { value: index, enumerable: true });
  }
  internal.define(global, "XPathResult", XPathResult);
  internal.define(global, "XPathExpression", XPathExpression);
  internal.define(global, "XPathEvaluator", XPathEvaluator);
  internal.define(global.Document.prototype, "evaluate", evaluate);
  internal.define(global.Document.prototype, "createExpression", createExpression);
  internal.define(global.Document.prototype, "createNSResolver", createNSResolver);
})
