// Named access by the name and id attributes (HTML Standard 7.2.2.3,
// 3.1.6, 4.10.3): the window, the document and forms, kept up to date
// by the document's name map.
document.body.innerHTML =
  '<form id=f name=searchform><input name=q value=x><input type=radio name=choice value=a>' +
  '<input type=radio name=choice value=b checked><input id=byid><img name=logo></form>' +
  '<img name=pic id=picture><embed name=plugin><object id=thing></object><div id=plain></div>' +
  '<iframe name=framed></iframe><img name=twin><form name=twin></form>';
var form = document.getElementById("f");

check("window: an img by name", window.pic === document.querySelector("img[name=pic]"));
check("window: a form by name", window.searchform === form);
check("window: any element by id", window.plain === document.getElementById("plain"));
check("window: not an input by name", window.q === undefined);
check("window: two named elements are a collection",
  window.twin instanceof HTMLCollection && window.twin.length === 2);
check("window: an iframe's name gives its window", window.framed === frames[0]);

check("document: a form by name", document.searchform === form);
check("document: an img by name, and by id when it has a name",
  document.pic === document.picture && document.pic.tagName === "IMG");
check("document: an embed by name, an object by id", document.plugin.tagName === "EMBED" &&
  document.thing.tagName === "OBJECT");
check("document: not a div by id", document.plain === undefined);
check("document: an iframe by name is its window", document.framed === frames[0]);
check("document: two named elements are a collection",
  document.twin instanceof HTMLCollection && document.twin.length === 2);
check("document: names override the prototype's members", (function () {
  var shadowing = document.createElement("form");
  shadowing.name = "title";
  document.body.appendChild(shadowing);
  var seen = document.title === shadowing;
  shadowing.remove();
  return seen && typeof document.title === "string";
})());
check("document: named properties are listed", Object.getOwnPropertyNames(document).indexOf("searchform") >= 0);

// The map follows the attributes and the tree.
var namedImage = document.querySelector("img[name=pic]");
namedImage.name = "renamed";
check("a renamed element moves in the map", window.pic === undefined && document.pic === undefined &&
  document.renamed === namedImage && document.picture === namedImage);
namedImage.removeAttribute("name");
check("an img without a name is not named by its id", document.picture === undefined &&
  window.picture === namedImage);
namedImage.remove();
check("a removed element leaves the map", window.picture === undefined && document.renamed === undefined);
var later = document.createElement("embed");
later.setAttribute("name", "later");
check("a disconnected element is not named", document.later === undefined);
document.body.appendChild(later);
check("an inserted element is named", document.later === later && window.later === later);
later.remove();

// Forms.
check("form: a control by name", form.q === form.querySelector("[name=q]"));
check("form: a control by id", form.byid === document.getElementById("byid"));
check("form: index", form[0] === form.q && form[5] === undefined);
check("form: radio buttons sharing a name are a RadioNodeList",
  form.choice instanceof RadioNodeList && form.choice.length === 2 && form.choice.value === "b");
form.choice.value = "a";
check("RadioNodeList.value checks the radio button", form.choice[0].checked && !form.choice[1].checked);
check("form: an img inside it by name", form.logo === form.querySelector("img"));
check("form: controls override the prototype's members", (function () {
  var submit = document.createElement("input");
  submit.name = "submit";
  form.appendChild(submit);
  var seen = form.submit === submit;
  submit.remove();
  return seen && typeof form.submit === "function";
})());
check("form.elements.namedItem gives a RadioNodeList for several",
  form.elements.namedItem("choice") instanceof RadioNodeList && form.elements.choice.length === 2 &&
  form.elements.q === form.q);
check("form: names are not enumerable", Object.keys(form).indexOf("q") < 0 &&
  Object.getOwnPropertyNames(form).indexOf("q") >= 0);
