// Trusted Types: the policy factory and the trusted values, then, once
// the document's CSP requires them, the sinks, eval and Function.
check("the interfaces", typeof trustedTypes === "object" && trustedTypes instanceof TrustedTypePolicyFactory &&
  typeof TrustedHTML === "function" && typeof TrustedScript === "function" && typeof TrustedScriptURL === "function");
var policy = trustedTypes.createPolicy("test", {
  createHTML: function (input) { return input.replace(/</g, "&lt;"); },
  createScript: function (input) { return input; },
  createScriptURL: function (input) { return input + "?checked"; }
});
var html = policy.createHTML("<b>x</b>");
check("a policy makes trusted values", html instanceof TrustedHTML && html.toString() === "&lt;b>x&lt;/b>" &&
  trustedTypes.isHTML(html) && !trustedTypes.isHTML("<b>") && JSON.stringify(html) === "\"&lt;b>x&lt;/b>\"");
check("a missing factory function throws", (function () {
  try { trustedTypes.createPolicy("other", {}).createHTML("x"); return false; } catch (e) { return e instanceof TypeError; }
})());
check("empty values", trustedTypes.emptyHTML.toString() === "" && trustedTypes.isScript(trustedTypes.emptyScript));
check("attribute and property types", trustedTypes.getAttributeType("script", "src") === "TrustedScriptURL" &&
  trustedTypes.getAttributeType("div", "onclick") === "TrustedScript" &&
  trustedTypes.getAttributeType("iframe", "srcdoc") === "TrustedHTML" &&
  trustedTypes.getAttributeType("div", "title") === null &&
  trustedTypes.getPropertyType("div", "innerHTML") === "TrustedHTML" &&
  trustedTypes.getPropertyType("script", "text") === "TrustedScript");
check("fromLiteral takes a template literal", TrustedHTML.fromLiteral`<i>a</i>`.toString() === "<i>a</i>");
check("eval runs a TrustedScript's code", eval(policy.createScript("1 + 2")) === 3);
check("a plain object stays as it is", (function () { var o = {}; return eval(o) === o; })());

var div = document.createElement("div");
div.innerHTML = "<i>before</i>";
check("without the CSP strings are fine", div.firstChild.localName === "i");

contentSecurityPolicy("require-trusted-types-for 'script'; trusted-types test default");

check("a string is refused by innerHTML", (function () {
  try { div.innerHTML = "<i>x</i>"; return false; } catch (e) { return e instanceof TypeError; }
})());
div.innerHTML = html;
check("a TrustedHTML is taken", div.textContent === "<b>x</b>");
check("eval of a string is refused", (function () {
  try { eval("1"); return false; } catch (e) { return e instanceof EvalError; }
})());
check("eval of a TrustedScript runs", eval(policy.createScript("2 * 3")) === 6);
check("a policy not in trusted-types is refused", (function () {
  try { trustedTypes.createPolicy("unknown", {}); return false; } catch (e) { return e instanceof TypeError; }
})());
check("a second policy of a name is refused", (function () {
  try { trustedTypes.createPolicy("test", {}); return false; } catch (e) { return e instanceof TypeError; }
})());
var sinks = [];
trustedTypes.createPolicy("default", {
  createHTML: function (input, type, sink) { sinks.push(type + ":" + sink); return input.toUpperCase(); },
  createScript: function (input) { return input; }
});
div.innerHTML = "<i>y</i>";
check("the default policy converts strings", div.firstChild.localName === "i" && div.textContent === "Y" &&
  sinks[0] === "TrustedHTML:Element innerHTML");
check("eval goes through the default policy", eval("4 + 1") === 5 && new Function("return 7")() === 7);
check("setAttribute of an event handler needs a TrustedScript", (function () {
  try { div.setAttribute("onclick", "x()"); return div.getAttribute("onclick") === "x()"; }
  catch (e) { return false; }
})());
