import Foundation

/// Redraws an email that was designed on white for dark mode, one colour at a time. Turning the whole page inside out would
/// be simpler, but it ruins photos and brand colours.
///
/// Pale backgrounds become dark ones of the same hue. Words are lightened until they stand out as much as they did before.
/// Pictures, strong colours, and anything drawn over a picture or a gradient stay as designed.
enum DarkEmail {
    /// The page stays hidden until the colours are done, so it never flashes white. If that never happens, it shows itself.
    static let waiting = "<style>html{visibility:hidden;animation:nightjar-show 0s 1.5s forwards}@keyframes nightjar-show{to{visibility:visible}}</style>"

    /// Runs in a world of its own, apart from the email. The email's own scripts never run at all.
    static func script(loadsImages: Bool) -> String { script.replacing("LOADS_IMAGES", with: "\(loadsImages)") }

    private static let script = #"""
    (() => {
      const root = document.documentElement, body = document.body;
      const show = () => { root.style.setProperty("animation", "none", "important"); root.style.setProperty("visibility", "visible", "important"); };
      try {
        // The same black as the page around it, `nightjarBase`.
        const page = [0, 0, 0], white = [255, 255, 255];
        const all = [root, body, ...body.querySelectorAll("*")];
        // Rather white than frozen.
        if (all.length > 12000) return;
        const parse = text => {
          const isWide = text.startsWith("color(");
          // The name of the colour space comes first, and can have numbers in it: "color(display-p3 …".
          if (isWide) text = text.replace(/^color\(\S+\s+/, "");
          const n = (text.match(/[\d.]+(?:e-?\d+)?/g) || []).map(Number);
          if (n.length < 3) return { c: white, a: 0 };
          const k = isWide ? 255 : 1;
          return { c: [n[0] * k, n[1] * k, n[2] * k], a: n.length > 3 ? n[3] : 1 };
        };
        const over = (top, under) => top.c.map((v, i) => v * top.a + under[i] * (1 - top.a));
        const light = c => { const [r, g, b] = c.map(v => { v /= 255; return v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; }); return 0.2126 * r + 0.7152 * g + 0.0722 * b; };
        const contrast = (a, b) => { const x = light(a), y = light(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); };
        const hsl = c => {
          const [r, g, b] = c.map(v => v / 255), max = Math.max(r, g, b), min = Math.min(r, g, b), l = (max + min) / 2, d = max - min;
          if (d < 0.001) return [0, 0, l];
          const h = max === r ? ((g - b) / d + 6) % 6 : max === g ? (b - r) / d + 2 : (r - g) / d + 4;
          return [h / 6, d / (1 - Math.abs(2 * l - 1)), l];
        };
        const rgb = ([h, s, l]) => { const f = n => { const k = (n + h * 12) % 12; return 255 * (l - s * Math.min(l, 1 - l) * Math.max(-1, Math.min(k - 3, 9 - k, 1))); }; return [f(0), f(8), f(4)]; };
        const text = c => `rgb(${c.map(v => Math.round(Math.max(0, Math.min(255, v)))).join(",")})`;
        const isStrong = c => { const [, s, l] = hsl(c); return light(c) < 0.22 || (s > 0.45 && l < 0.72); };
        const darker = c => {
          if (isStrong(c)) return c;
          const [h, s, l] = hsl(c);
          return l > 0.985 ? page : rgb([h, s * 0.55, 0.06 + (1 - l) * 0.5]);
        };
        const readable = (c, was, now) => {
          const before = contrast(c, was);
          // Hidden on purpose, such as the preview line many emails start with, so it stays hidden.
          if (before < 1.3) return now;
          let [h, s, l] = hsl(c);
          // Coloured words keep their colour, which would wash out if they were made as bright as plain ones.
          const wanted = Math.min(Math.max(before, 4.5), s > 0.3 && l > 0.08 ? 5.5 : 13);
          if (contrast(c, now) >= Math.min(wanted, 7)) return c;
          const step = light(now) < 0.18 ? 0.025 : -0.025;
          while ((step > 0 ? l < 1 : l > 0) && contrast(rgb([h, s, l]), now) < wanted) l += step;
          return rgb([h, s, Math.max(0, Math.min(1, l))]);
        };
        const known = new Map(), writes = [];
        for (const e of all) {
          const above = known.get(e.parentElement) || { was: white, now: page, keeps: false };
          const css = getComputedStyle(e), own = parse(css.backgroundColor);
          // Pictures that aren't loaded count for nothing, but there can be a gradient behind them.
          const picture = LOADS_IMAGES ? css.backgroundImage : css.backgroundImage.replace(/url\(\s*(["']?)(?:https?:)?\/\/.*?\1\s*\)/gi, "");
          const hasPicture = /url\(|gradient\(/i.test(picture);
          let { was, now, keeps } = above;
          if (own.a > 0) was = over(own, was);
          if (hasPicture) {
            keeps = true; now = was;
            if (!above.keeps) writes.push([e, "background-color", text(was)]);
          } else if (own.a > 0.6) {
            now = darker(was); keeps = false;
            writes.push([e, "background-color", text(now)]);
          } else if (own.a > 0) now = keeps ? was : over(own, now);
          known.set(e, { was, now, keeps });
          const words = parse(css.color);
          // See-through words are another way to hide a preview line. Half see-through ones are only quieter.
          if (words.a > 0) writes.push([e, "color", text(keeps ? over(words, was) : readable(over(words, was), was, now))]);
          if (!keeps) for (const side of ["top", "right", "bottom", "left"]) {
            if (parseFloat(css.getPropertyValue(`border-${side}-width`)) === 0) continue;
            const line = parse(css.getPropertyValue(`border-${side}-color`));
            if (line.a === 0) continue;
            const [h, s, l] = hsl(line.c);
            if (s > 0.45 && l > 0.25 && l < 0.72) continue;
            // White lines on white stay unseen. Others are quiet but visible.
            writes.push([e, `border-${side}-color`, text(contrast(line.c, was) < 1.05 ? now : rgb([h, s * 0.5, Math.min(0.42, 0.2 + (1 - l) * 0.25)]))]);
          }
        }
        for (const [e, name, value] of writes) e.style.setProperty(name, value, "important");
        // Black on the page's own black, so the two are one. Anything else it was given stays.
        const base = known.get(root);
        if (!base.keeps && base.now === page) root.style.setProperty("background", "transparent", "important");
        root.classList.add("nightjar-dark");
      } finally { show(); }
    })()
    """#
}
