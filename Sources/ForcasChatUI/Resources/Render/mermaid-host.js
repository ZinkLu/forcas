// Controlled offline Mermaid rendering host for ChatVisualRenderer.
// Runs inside an opaque-origin, network-denied offscreen WKWebView with strict CSP.
(function () {
  const stage = document.getElementById("stage");

  function applyTheme(dark, bg) {
    document.documentElement.style.colorScheme = dark ? "dark" : "light";
    document.documentElement.style.backgroundColor = bg;
    document.body.style.backgroundColor = bg;
    document.body.style.color = dark ? "#f5f7fb" : "#14161a";
  }

  window.__forcasRenderDiagram = async function (source, dark, bg, maxH, seq) {
    applyTheme(dark, bg);
    stage.style.padding = "6px 4px";
    stage.replaceChildren();
    mermaid.initialize({
      startOnLoad: false,
      securityLevel: "strict",
      maxTextSize: 49152,
      suppressErrorRendering: true,
      theme: dark ? "dark" : "neutral",
      htmlLabels: false,
    });
    try {
      const result = await mermaid.render("diagram_" + seq, source);
      stage.innerHTML = result.svg;
      const svg = stage.querySelector("svg");
      if (svg) {
        svg.style.maxHeight = (maxH - 12) + "px";
        svg.style.maxWidth = "100%";
        svg.style.height = "auto";
      }
    } catch (_) {
      const pre = document.createElement("pre");
      pre.textContent = source;
      stage.appendChild(pre);
    }
    await Promise.race([document.fonts.ready, new Promise(r => setTimeout(r, 100))]);
    void stage.offsetHeight;
    await new Promise(r => setTimeout(r, 0));
    const rect = stage.getBoundingClientRect();
    return Math.min(maxH, Math.max(40, Math.ceil(rect.height + 4)));
  };
})();
