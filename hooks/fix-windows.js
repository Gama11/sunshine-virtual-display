// Sunveil: KWin script, loaded once by stream-end.sh after the monitors return.
//
// KWin can place windows on a re-enabled output before the panel has reserved
// its space again, leaving them underneath it (KDE bugs 505487, 511071).
// Only edges occupied by a panel are corrected; everything else stays put.

function fixWindow(w) {
    if (!w.normalWindow || w.fullScreen || w.minimized) return;

    const usable = workspace.clientArea(KWin.MaximizeArea, w); // minus panels
    const screen = workspace.clientArea(KWin.ScreenArea, w);   // whole output
    const g = w.frameGeometry;

    const uR = usable.x + usable.width,  uB = usable.y + usable.height;
    const sR = screen.x + screen.width,  sB = screen.y + screen.height;
    const gR = g.x + g.width,            gB = g.y + g.height;

    // Overlap with the panel strip on each side (1px tolerance for scaling).
    const left   = usable.x > screen.x + 1 && g.x < usable.x - 1;
    const top    = usable.y > screen.y + 1 && g.y < usable.y - 1;
    const right  = uR < sR - 1 && gR > uR + 1;
    const bottom = uB < sB - 1 && gB > uB + 1;
    if (!left && !top && !right && !bottom) return;

    // MaximizeMode: 1 = vertical, 2 = horizontal. Older Plasma 6 releases don't
    // expose it, so fall back to "covers the whole output".
    let vert, horiz;
    if (w.maximizeMode !== undefined) {
        vert  = (w.maximizeMode & 1) !== 0;
        horiz = (w.maximizeMode & 2) !== 0;
    } else {
        vert = horiz = Math.abs(g.width - screen.width) <= 1
                    && Math.abs(g.height - screen.height) <= 1;
    }
    if (vert || horiz) {
        // Toggle, so KWin recomputes the geometry against the current panel.
        w.setMaximize(false, false);
        w.setMaximize(vert, horiz);
        return;
    }

    if (!w.moveable) return;
    let x = g.x, y = g.y, width = g.width, height = g.height;
    if (w.resizeable) {
        if (left || right)  width  = Math.min(width, usable.width);
        if (top  || bottom) height = Math.min(height, usable.height);
    }
    if (right)  x = uR - width;
    if (bottom) y = uB - height;
    // Left/top last: keep the title bar reachable if the window can't shrink.
    if (left || (right && x < usable.x))  x = usable.x;
    if (top || (bottom && y < usable.y))  y = usable.y;
    w.frameGeometry = { x: x, y: y, width: width, height: height };
}

workspace.windowList().forEach(fixWindow);
