// The editor's HTML holds diagrams and formulas as the text they are written in; only the window draws them. A PDF or an
// HTML file has nothing that could, so draw them here first, with the editor's own renderers, and hand over the pictures.
// This runs in a page of its own (`ExportedDrawings.swift`): the renderers share names, styles and settings across a page,
// and the window's drawings have to be left as they are.
(function () {
  "use strict";
  var CDN = "vditor";
  // The first of a kind loads its renderer from disk, which can take a while on a busy Mac.
  var PATIENCE = 15000;

  function processed(item) {
    return item.getAttribute("data-processed") === "true" || item.classList.contains("vditor-reset--error");
  }
  function hasPicture(item) { return !!item.querySelector("svg") || item.classList.contains("vditor-reset--error"); }
  function pause(milliseconds) { return new Promise(function (resolve) { setTimeout(resolve, milliseconds); }); }

  // Makes a chart draw whole and at rest in one go. Otherwise ECharts draws a big one in parts, of which some never reach the
  // SVG, and a moving one is caught at its start. A preprocessor of ECharts' own would miss a `media` entry with no query.
  function atOnce(node, holder) {
    if (!node || typeof node !== "object") { return; }
    if (Array.isArray(node)) { node.forEach(function (part) { atOnce(part, holder); }); return; }
    if (node.animation) { node.animation = false; }
    [].concat(node.keyframeAnimation || []).forEach(function (motion) {
      var last = (motion.keyframes || []).reduce(function (a, b) { return b.percent >= a.percent ? b : a; }, { percent: 0 });
      Object.keys(last).forEach(function (key) {
        if (key === "percent" || key === "easing") { return; }
        node[key] = last[key] && typeof last[key] === "object" ? Object.assign({}, node[key], last[key]) : last[key];
      });
    });
    delete node.keyframeAnimation;
    // SVG doesn't measure a picture as a canvas does: one without both sizes goes missing or lands elsewhere.
    if (typeof node.image === "string" && ![node, holder || {}].some(function (sized) { return sized.width > 0 && sized.height > 0; })) {
      throw new Error("a picture of unknown size");
    }
    [].concat(node.series || []).forEach(function (series) {
      if (!series || typeof series !== "object") { return; }
      series.animation = false;
      series.progressive = 0;
      if (series.type === "graph") { series.force = Object.assign({}, series.force, { layoutAnimation: false }); }
      var renderItem = series.renderItem;
      if (typeof renderItem === "function") {
        series.renderItem = function () {
          var drawn = renderItem.apply(this, arguments);
          atOnce(drawn);
          return drawn;
        };
      }
    });
    Object.keys(node).forEach(function (key) { atOnce(node[key], node); });
  }

  // True for what would need its server whenever the file is read.
  function isElsewhere(attribute) {
    var value = attribute.value;
    if (attribute.localName === "href") { return !/^(#|data:image\/)/.test(value); }
    return /(image-set|src)\(/i.test(value) || (value.match(/url\(\s*["']?\s*[^"')\s]/gi) || []).some(function (start) { return !/#$/.test(start); });
  }

  // ECharts draws on a canvas unless it is told otherwise. HTML can't carry a canvas, and a Mac whose WebKit can't read one
  // back hands over an empty picture without an error. So charts are drawn as SVG here, like every other diagram. Vditor
  // loads ECharts itself, and leaves that out when its script is on the page already.
  var svgCharts;
  function chartsAsSVG() {
    svgCharts = svgCharts || new Promise(function (resolve, reject) {
      var script = document.createElement("script");
      script.id = "vditorEchartsScript";
      script.src = CDN + "/dist/js/echarts/echarts.min.js";
      script.onload = function () {
        var init = window.echarts.init;
        window.echarts.init = function (item, theme) {
          var chart = init(item, theme, { renderer: "svg" }), setOption = chart.setOption;
          chart.setOption = function (option) {
            atOnce(option);
            option.animation = false;
            return setOption.apply(chart, arguments);
          };
          return chart;
        };
        resolve();
      };
      script.onerror = function () { reject(new Error("no charts")); };
      document.head.appendChild(script);
    });
    return svgCharts;
  }

  // The elements themselves: ECharts' own text form of a chart doesn't escape quotes, and adds movement and hovering.
  function chartToDrawing(item) {
    var chart = window.echarts.getInstanceByDom(item), svg = item.querySelector("svg");
    if (!chart || !svg) { throw new Error("no chart"); }
    svg = svg.cloneNode(true);
    chart.dispose();
    svg.removeAttribute("style");
    svg.setAttribute("role", "figure");
    svg.setAttribute("aria-label", "Chart");
    item.replaceChildren(svg);
    if (Array.from(svg.querySelectorAll("*")).some(function (node) { return Array.from(node.attributes).some(isElsewhere); })) { throw new Error("needs a server"); }
  }

  // The picture itself, not a link to the server that drew it: the file may be read offline, or years from now.
  async function plantumlToImage(item) {
    var link = item.querySelector("object"), limit = new AbortController();
    if (!link) { throw new Error("no picture"); }
    var timer = setTimeout(function () { limit.abort(); }, 8000);
    try {
      var answer = await fetch(link.data, { signal: limit.signal, credentials: "omit", referrerPolicy: "no-referrer" });
      var text = await answer.text();
      if (!answer.ok || text.indexOf("<svg") < 0) { throw new Error("no picture"); }
      var image = document.createElement("img");
      image.src = "data:image/svg+xml;base64," + btoa(Array.from(new TextEncoder().encode(text), function (byte) { return String.fromCharCode(byte); }).join(""));
      image.alt = "Diagram";
      await image.decode();
      item.replaceChildren(image);
    } finally { clearTimeout(timer); }
  }

  // Waits until a drawing that glides into place has come to rest.
  async function atRest(item) {
    var before = "", same = 0, given = performance.now() + PATIENCE;
    await pause(600);
    while (same < 3 && performance.now() < given) {
      await pause(80);
      same = item.innerHTML === before ? same + 1 : 0;
      before = item.innerHTML;
    }
    if (same < 3) { throw new Error("still moving"); }
  }

  // `alone`: this renderer stops at its first bad diagram, so each one gets a turn of its own.
  var KINDS = {
    math: {
      draw: function (host) { Vditor.mathRender(host, { cdn: CDN, math: { engine: "KaTeX", inlineDigit: true } }); },
      done: function (item) { return item.hasAttribute("data-math"); },
      finish: function (item) {
        // KaTeX hides its letters from VoiceOver, so give it the formula to read.
        item.setAttribute("role", "math");
        item.setAttribute("aria-label", item.getAttribute("data-math"));
        item.removeAttribute("data-math");
        // A line can break between a formula's parts, but not inside one. On a phone, a part this wide has to scroll.
        if (Array.from(item.querySelectorAll(".katex .base")).some(function (part) { return part.getBoundingClientRect().width > 300; })) {
          item.classList.add("ouro-wide-formula");
        }
      }
    },
    mermaid: { draw: function (host, theme) { Vditor.mermaidRender(host, CDN, theme); }, done: processed },
    graphviz: { draw: function (host) { Vditor.graphvizRender(host, CDN); }, done: hasPicture },
    plantuml: {
      draw: function (host) { Vditor.plantumlRender(host, CDN); },
      done: function (item) { return !!item.querySelector("object") || item.classList.contains("vditor-reset--error"); },
      finish: plantumlToImage
    },
    echarts: { draw: async function (host, theme) { await chartsAsSVG(); Vditor.chartRender(host, CDN, theme); }, done: processed, finish: chartToDrawing, height: "420px" },
    mindmap: { draw: async function (host, theme) { await chartsAsSVG(); Vditor.mindmapRender(host, CDN, theme); }, done: processed, finish: chartToDrawing, height: "420px" },
    flowchart: { alone: true, draw: function (host) { Vditor.flowchartRender(host, CDN); }, done: processed },
    abc: { alone: true, draw: function (host) { Vditor.abcRender(host, CDN); }, done: processed },
    smiles: { alone: true, draw: function (host, theme) { Vditor.SMILESRender(host, CDN, theme); }, done: processed },
    markmap: {
      alone: true,
      draw: function (host) { Vditor.markmapRender(host, CDN); },
      done: function (item) { return !!item.querySelector("svg g"); },
      finish: atRest
    }
  };
  var KIND = new RegExp("^language-(" + Object.keys(KINDS).join("|") + ")$");

  function kindOf(element) {
    var name = Array.from(element.classList).find(function (value) { return KIND.test(value); });
    return name && KIND.exec(name)[1];
  }

  // A drawing is made smaller where there is less room than it was drawn in. Without a viewBox it would be cut off.
  function letItScale(item) {
    Array.from(item.querySelectorAll("svg")).forEach(function (svg) {
      if (svg.ownerSVGElement || svg.closest(".katex")) { return; }
      if (!svg.hasAttribute("viewBox")) {
        var box = svg.getBoundingClientRect();
        if (!(box.width > 0 && box.height > 0)) { throw new Error("nothing drawn"); }
        svg.setAttribute("viewBox", "0 0 " + box.width + " " + box.height);
        svg.setAttribute("width", box.width);
        svg.setAttribute("height", box.height);
        svg.style.width = "";
      }
      if (!svg.style.maxWidth) { svg.style.maxWidth = "100%"; }
      svg.style.height = "auto";
    });
  }

  // A renderer can leave an empty frame, or a picture that only says it failed. The text is worth more than either.
  function checkPicture(item) {
    var failed = item.querySelector('.error-icon, svg[aria-roledescription="error"]');
    var drawn = item.querySelector("img, .katex") || Array.from(item.querySelectorAll(
      "svg path, svg line, svg rect, svg circle, svg ellipse, svg polygon, svg polyline, svg text, svg image, svg use, svg foreignObject"
    )).some(function (shape) { return !shape.closest("defs, marker, clipPath, mask, symbol"); });
    if (failed || !drawn) { throw new Error("not drawn"); }
  }

  // Names inside a drawing would otherwise answer the document's own links: "database" is in every sequence diagram.
  var drawings = 0;
  function keepNamesApart(item) {
    Array.from(item.querySelectorAll("svg")).forEach(function (svg) {
      if (svg.ownerSVGElement) { return; }
      var prefix = "ouro-drawing-" + (++drawings) + "-", names = new Set();
      [svg].concat(Array.from(svg.querySelectorAll("[id]"))).forEach(function (node) {
        if (node.id) { names.add(node.id); node.id = prefix + node.id; }
      });
      function renamed(value) {
        return value.replace(/url\((["']?)#([^"')]+)\1\)/g, function (whole, quote, name) {
          return names.has(name) ? "url(#" + prefix + name + ")" : whole;
        });
      }
      [svg].concat(Array.from(svg.querySelectorAll("*"))).forEach(function (node) {
        Array.from(node.attributes).forEach(function (attribute) {
          var value = attribute.value, next = value;
          if (attribute.localName === "href" && value[0] === "#" && names.has(value.slice(1))) { next = "#" + prefix + value.slice(1); }
          else if (/^aria-(labelledby|describedby)$/.test(attribute.name)) {
            next = value.split(/\s+/).map(function (name) { return names.has(name) ? prefix + name : name; }).join(" ");
          } else if (value.indexOf("url(") >= 0) { next = renamed(value); }
          if (next !== value) { attribute.value = next; }
        });
        if (node.localName === "style") {
          node.textContent = renamed(node.textContent).replace(/#([\w-]+)(?=[^{}]*\{)/g, function (whole, name) {
            return names.has(name) ? "#" + prefix + name : whole;
          });
        }
      });
    });
  }

  // Draws `jobs` together. One that never finishes keeps its text, and doesn't hold up the others for good.
  async function drawTogether(kind, jobs, theme, stage) {
    var rules = KINDS[kind], host = document.createElement("div");
    stage.appendChild(host);
    jobs.forEach(function (job) {
      var turn = document.createElement("div");
      // A fenced formula stands on a line of its own, as `$$` does.
      job.item = document.createElement(kind === "math" && job.source.tagName === "CODE" ? "div" : job.source.tagName);
      job.item.className = "language-" + kind;
      if (job.source.hasAttribute("data-code")) { job.item.setAttribute("data-code", job.source.getAttribute("data-code")); }
      // A chart fills the height it is given, and is read line by line.
      if (rules.height) { job.item.style.cssText = "white-space:pre;height:" + rules.height; }
      job.item.textContent = job.source.textContent;
      turn.appendChild(job.item);
      host.appendChild(turn);
      job.turn = turn;
    });
    var failed = false, fail = function () { failed = true; };
    window.addEventListener("unhandledrejection", fail);
    try {
      await rules.draw(host, theme);
      var waiting = jobs, moved = performance.now();
      while (waiting.length && !(rules.alone && failed) && performance.now() - moved < PATIENCE) {
        await pause(15);
        // Markmap puts its picture in a new element beside the text.
        var left = waiting.filter(function (job) {
          job.item = job.turn.querySelector(".language-" + kind + ",.vditor-reset--error") || job.item;
          return !rules.done(job.item);
        });
        if (left.length < waiting.length) { moved = performance.now(); }
        waiting = left;
      }
      for (var i = 0; i < jobs.length; i++) {
        // One bad drawing keeps its text, and never costs the person the rest of the file.
        try {
          if (waiting.indexOf(jobs[i]) >= 0 || jobs[i].item.classList.contains("vditor-reset--error")) { throw new Error("not drawn"); }
          if (rules.finish) { await rules.finish(jobs[i].item); }
          checkPicture(jobs[i].item);
          letItScale(jobs[i].item);
          keepNamesApart(jobs[i].item);
          place(jobs[i], kind);
        } catch (error) { keepText(jobs[i].source); }
      }
    } catch (error) {
      jobs.forEach(function (job) { keepText(job.source); });
    } finally {
      window.removeEventListener("unhandledrejection", fail);
      host.remove();
    }
  }

  function place(job, kind) {
    var source = job.source, item = job.item, fence = source.parentElement;
    item.removeAttribute("data-processed");
    if (kind === "math") {
      item.classList.remove("language-math");
    } else {
      item.className = "ouro-drawing";
      item.removeAttribute("data-code");
      if (KINDS[kind].height) { item.removeAttribute("style"); }
    }
    (fence && fence.tagName === "PRE" ? fence : source).replaceWith(item);
  }

  // Text that couldn't be drawn stays readable, line by line, as code.
  function keepText(source) {
    if (source.tagName !== "DIV" || !source.parentNode) { return; }
    var pre = document.createElement("pre"), code = document.createElement("code");
    code.textContent = source.textContent;
    pre.appendChild(code);
    source.replaceWith(pre);
  }

  window.ouroDrawForExport = async function (html, theme) {
    // A template runs no script, loads no picture and moves nothing into a head.
    var page = document.createElement("template");
    page.innerHTML = html;
    var jobs = {};
    page.content.querySelectorAll('[class*="language-"]').forEach(function (source) {
      var kind = kindOf(source);
      if (!kind || !source.textContent.trim()) { return; }
      (jobs[kind] = jobs[kind] || []).push({ source: source });
    });
    var kinds = Object.keys(jobs);
    if (!kinds.length) { return html; }
    var stage = document.createElement("div");
    stage.setAttribute("aria-hidden", "true");
    // On the page but out of sight: a renderer measures its words, and reads no text from something hidden.
    stage.style.cssText = "position:fixed;left:-10000px;top:0;width:720px;";
    document.body.appendChild(stage);
    try {
      for (var i = 0; i < kinds.length; i++) {
        var kind = kinds[i];
        var turns = KINDS[kind].alone ? jobs[kind].map(function (job) { return [job]; }) : [jobs[kind]];
        for (var t = 0; t < turns.length; t++) { await drawTogether(kind, turns[t], theme, stage); }
      }
    } finally {
      stage.remove();
    }
    return page.innerHTML;
  };
})();
