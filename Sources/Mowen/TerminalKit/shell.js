// SPDX-License-Identifier: MPL-2.0
// xterm.js 6.0.0 + @xterm/addon-fit 0.11.0. Only the bundled terminal page has this bridge.
const terminal = new Terminal({
    cursorBlink: true, fontSize: 12, fontFamily: 'Menlo, monospace', lineHeight: 1.18,
    minimumContrastRatio: 4.5
});
const fit = new FitAddon.FitAddon();
terminal.loadAddon(fit);
const element = document.getElementById('term');
terminal.open(element);
window.applyTheme = (theme, dark, glass) => {
    // Keep colored text legible when the native view is translucent.
    terminal.options.minimumContrastRatio = glass ? 6 : 4.5;
    document.documentElement.style.backgroundColor = theme.background;
    terminal.options.theme = theme;
    document.documentElement.style.colorScheme = dark ? 'dark' : 'light';
    element.style.setProperty('--terminal-paper', theme.cursorAccent);
    element.style.setProperty('--terminal-ink', theme.foreground);
    element.style.opacity = '1';
};
const post = data => window.webkit.messageHandlers.shell.postMessage(data);
terminal.onData(input => post({input}));
terminal.onResize(({cols, rows}) => post({cols, rows}));
new ResizeObserver(() => { if (element.clientWidth > 50 && element.clientHeight > 50) fit.fit(); }).observe(element);
window.output = data => terminal.write(Uint8Array.from(atob(data), c => c.charCodeAt(0)));
window.resetScreen = () => terminal.clear();
fit.fit();
post({ready:true, cols:terminal.cols, rows:terminal.rows});
terminal.focus();
