// Bundled with Mermaid in the network-denied preview frame and offscreen snapshot host.
(function () {
  const mermaid = window.mermaid;
  if (!mermaid) return;
  const limit = 49152;
  function configure(dark) {
    mermaid.initialize({
      startOnLoad: false,
      securityLevel: "strict",
      maxTextSize: limit,
      suppressErrorRendering: true,
      theme: dark ? "dark" : "neutral",
      htmlLabels: false,
    });
  }

  // Install the offline API before the page's own scripts. A CDN import cannot run in srcdoc.
  const theme = document.currentScript.dataset.theme;
  if (theme) {
    mermaid.startOnLoad = false;
    configure(theme === "dark");
    window.addEventListener("load", async () => {
      const blocks = document.querySelectorAll(".mermaid, pre.language-mermaid, pre > code.language-mermaid");
      if (!blocks.length) return;
      // The page may have called initialize(). Keep strict settings for the blocks we draw.
      configure(theme === "dark");
      let seq = 0;
      for (const block of blocks) {
        if (!(block instanceof HTMLElement) || !block.isConnected) continue;
        if (block.hasAttribute("data-processed") || block.querySelector("svg")) continue;
        const source = block.textContent.trim();
        if (!source || source.length > limit) continue;
        block.setAttribute("data-processed", "true");
        try {
          const result = await mermaid.render("forcas_diagram_" + ++seq, source);
          block.innerHTML = result.svg;
        } catch {
          // Leave the original, selectable source in place and continue with the next diagram.
          block.removeAttribute("data-processed");
        }
      }
    }, { once: true });
    return;
  }

  const stage = document.getElementById("stage");
  window.__forcasRenderDiagram = async function (source, dark, bg, maxH, seq) {
    if (!source || source.length > limit) return 0;
    document.documentElement.style.colorScheme = dark ? "dark" : "light";
    document.documentElement.style.backgroundColor = bg;
    document.body.style.backgroundColor = bg;
    document.body.style.color = dark ? "#f5f7fb" : "#14161a";
    stage.style.padding = "6px 4px";
    stage.replaceChildren();
    configure(dark);
    try {
      const result = await mermaid.render("diagram_" + seq, source);
      stage.innerHTML = result.svg;
      const svg = stage.querySelector("svg");
      if (!svg) return 0;
      svg.style.maxHeight = (maxH - 12) + "px";
      svg.style.maxWidth = "100%";
      svg.style.height = "auto";
    } catch {
      // No snapshot: the canvas keeps its copyable code block.
      return 0;
    }
    await Promise.race([document.fonts.ready, new Promise(r => setTimeout(r, 100))]);
    void stage.offsetHeight;
    await new Promise(r => setTimeout(r, 0));
    const rect = stage.getBoundingClientRect();
    return Math.min(maxH, Math.max(40, Math.ceil(rect.height + 4)));
  };
})();
