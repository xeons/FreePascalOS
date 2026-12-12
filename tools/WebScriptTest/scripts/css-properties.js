// CSSOM's CSS property attributes: accessor pairs on
// CSSStyleProperties.prototype for every supported property, camel-cased,
// dashed and webkit-cased, as Firefox has them.
var proto = CSSStyleProperties.prototype;
check("the properties are attributes of CSSStyleProperties.prototype",
  "color" in proto && "backgroundColor" in proto && "background-color" in proto &&
  Object.prototype.hasOwnProperty.call(proto, "color"));
check("not of CSSStyleDeclaration.prototype", !("color" in CSSStyleDeclaration.prototype) &&
  !Object.prototype.hasOwnProperty.call(CSSStyleDeclaration.prototype, "backgroundColor"));
var descriptor = Object.getOwnPropertyDescriptor(proto, "backgroundColor");
check("an accessor pair, enumerable and configurable", descriptor !== undefined &&
  typeof descriptor.get === "function" && typeof descriptor.set === "function" && descriptor.enumerable &&
  descriptor.configurable && descriptor.get.name === "get backgroundColor" && descriptor.set.length === 1);
check("webkit spellings: WebkitTransform, webkitTransform and -webkit-transform",
  "WebkitTransform" in proto && "webkitTransform" in proto && "-webkit-transform" in proto);
check("float and cssFloat", "float" in proto && "cssFloat" in proto);
check("no attribute for unknown names or custom properties", !("notAProperty" in proto) &&
  !("--custom" in proto) && !("webkitColor" in proto));
check("listed by Object.keys", Object.keys(proto).indexOf("zIndex") >= 0 &&
  Object.getOwnPropertyNames(proto).indexOf("border-top-color") >= 0);
check("the getter checks its this", (function () {
  try { descriptor.get.call({}); return false; } catch (e) { return e instanceof TypeError; }
})());

var element = document.createElement("div");
document.body.appendChild(element);
var style = element.style;
check("the style object has no own property attributes", !Object.prototype.hasOwnProperty.call(style, "color"));
style.color = "red";
style["background-color"] = "blue";
style.webkitTransform = "rotate(1deg)";
check("setting through each spelling writes the style attribute",
  element.getAttribute("style").indexOf("color: red") >= 0 &&
  element.getAttribute("style").indexOf("background-color: blue") >= 0 &&
  style.transform === "rotate(1deg)" && style.WebkitTransform === "rotate(1deg)");
check("reading through each spelling", style.backgroundColor === "blue" && style["background-color"] === "blue" &&
  style.color === "red" && style.marginTop === "");
style.cssFloat = "left";
check("float and cssFloat are the same property", style.float === "left" && style.cssFloat === "left");
style.color = null;
check("null empties the property", style.color === "" && element.getAttribute("style").indexOf("color: red") < 0);
style.fooBar = "1";
check("an unknown name is an expando", style.fooBar === "1" && Object.prototype.hasOwnProperty.call(style, "fooBar"));
var overridden = Object.create(style);
check("the attributes work through a derived object only on the style itself", (function () {
  try { return overridden.color === undefined; } catch (e) { return e instanceof TypeError; }
})());

var sheetElement = document.createElement("style");
sheetElement.textContent = ".x { color: green; }";
document.head.appendChild(sheetElement);
var ruleStyle = sheetElement.sheet.cssRules[0].style;
check("a rule's style has them too", ruleStyle.color === "green" && ruleStyle instanceof CSSStyleProperties);
ruleStyle.backgroundColor = "black";
check("and writes its rule", sheetElement.sheet.cssRules[0].cssText.indexOf("background-color: black") >= 0);

var computed = getComputedStyle(element);
check("getComputedStyle answers the attributes", typeof computed.color === "string" &&
  "backgroundColor" in computed && !("notAProperty" in computed) && computed.notAProperty === undefined);
check("the computed style is read only", (function () {
  try { computed.color = "red"; return false; } catch (e) { return e.name === "NoModificationAllowedError"; }
})());
element.remove();
sheetElement.remove();
