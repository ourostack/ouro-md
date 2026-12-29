// The editor's HTML holds diagrams and formulas as the text they are written in; only the window draws them. A PDF or an
// HTML file has nothing that could, so draw them here first, with the editor's own renderers, and hand over the pictures.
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

  // Charts are a canvas, which HTML can't carry, and they arrive in motion.
  async function chartToImage(item) {
    var canvas = item.querySelector("canvas"), chart = canvas && window.echarts && window.echarts.getInstanceByDom(item);
    if (!chart) { return; }
    var still = new Promise(function (resolve) { chart.on("finished", resolve); });
    chart.setOption({ animation: false });
    await Promise.race([still, pause(3000)]);
    var image = document.createElement("img");
    image.src = chart.getDataURL({ pixelRatio: 2 });
    image.width = chart.getWidth();
    image.height = chart.getHeight();
    image.alt = "Chart";
    chart.dispose();
    item.replaceChildren(image);
    await image.decode().catch(function () {});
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
      }
    },
    mermaid: { draw: function (host, theme) { Vditor.mermaidRender(host, CDN, theme); }, done: processed },
    graphviz: { draw: function (host) { Vditor.graphvizRender(host, CDN); }, done: hasPicture },
    plantuml: {
      draw: function (host) { Vditor.plantumlRender(host, CDN); },
      done: function (item) { return !!item.querySelector("object") || item.classList.contains("vditor-reset--error"); }
    },
    echarts: { draw: function (host, theme) { Vditor.chartRender(host, CDN, theme); }, done: processed, finish: chartToImage, height: "420px" },
    mindmap: { draw: function (host, theme) { Vditor.mindmapRender(host, CDN, theme); }, done: processed, finish: chartToImage, height: "420px" },
    flowchart: { alone: true, draw: function (host) { Vditor.flowchartRender(host, CDN); }, done: processed },
    abc: { alone: true, draw: function (host) { Vditor.abcRender(host, CDN); }, done: processed },
    smiles: { alone: true, draw: function (host, theme) { Vditor.SMILESRender(host, CDN, theme); }, done: processed },
    markmap: {
      alone: true,
      draw: function (host) { Vditor.markmapRender(host, CDN); },
      done: function (item) { return !!item.querySelector("svg g"); },
      // It glides into place.
      finish: function () { return pause(900); }
    }
  };
  var KIND = new RegExp("^language-(" + Object.keys(KINDS).join("|") + ")$");

  function kindOf(element) {
    var name = Array.from(element.classList).find(function (value) { return KIND.test(value); });
    return name && KIND.exec(name)[1];
  }

  // A drawing without a viewBox is cut off, not scaled, where there is less room than it was drawn in.
  function letItScale(item) {
    Array.from(item.querySelectorAll("svg")).forEach(function (svg) {
      if (svg.hasAttribute("viewBox") || svg.ownerSVGElement || svg.closest(".katex")) { return; }
      var box = svg.getBoundingClientRect();
      if (!(box.width > 0 && box.height > 0)) { return; }
      svg.setAttribute("viewBox", "0 0 " + box.width + " " + box.height);
      svg.setAttribute("width", box.width);
      svg.setAttribute("height", box.height);
      svg.style.width = svg.style.height = "";
      svg.style.maxWidth = "100%";
      svg.style.height = "auto";
    });
  }

  // Draws `jobs` together. One that never finishes keeps its text, and doesn't hold up the others for good.
  async function drawTogether(kind, jobs, theme, stage) {
    var rules = KINDS[kind], host = document.createElement("div");
    stage.appendChild(host);
    jobs.forEach(function (job) {
      var turn = document.createElement("div");
      job.item = document.createElement(job.source.tagName);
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
      rules.draw(host, theme);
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
        if (waiting.indexOf(jobs[i]) >= 0) { continue; }
        if (rules.finish) { await rules.finish(jobs[i].item); }
        letItScale(jobs[i].item);
        place(jobs[i], kind);
      }
      waiting.forEach(function (job) { keepText(job.source); });
    } finally {
      window.removeEventListener("unhandledrejection", fail);
      host.remove();
    }
  }

  function place(job, kind) {
    var source = job.source, item = job.item, fence = source.parentElement;
    item.removeAttribute("data-processed");
    if (kind === "math") {
      if (source.tagName !== "CODE") { source.replaceWith(item); return; }
      // A formula in a fence would keep the grey box of code around it.
      var line = document.createElement("div");
      line.append.apply(line, Array.from(item.childNodes));
      ["role", "aria-label"].forEach(function (name) { line.setAttribute(name, item.getAttribute(name)); });
      item = line;
    } else {
      item.className = "ouro-drawing";
      item.removeAttribute("data-code");
      if (KINDS[kind].height) { item.removeAttribute("style"); }
    }
    (fence && fence.tagName === "PRE" ? fence : source).replaceWith(item);
  }

  // Text that couldn't be drawn stays readable, line by line, as code.
  function keepText(source) {
    if (source.tagName !== "DIV") { return; }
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
