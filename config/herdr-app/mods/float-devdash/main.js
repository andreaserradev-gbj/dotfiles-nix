// Floating float-devdash: start the program with no pane in the focused pane's folder, as a helper of
// the focused terminal (it shows under it in the sidebar and ends with it), then peek at it
// over the tab. Quitting the program ends the terminal and closes the peek. Opened by a key
// (mod.open) as a 1 px overlay that closes itself once the peek is up.
// The other float-* mods hold the same code: mods can't import from another mod's folder.
import { View, div } from "gpui-kit";
import { hc, exec, run, focused, terminals, home, props, closeOverlay, checking, notify } from "herdr";

const ARGV = ["zsh", "-ic", "devdash"];

export default class Float extends View {
  init(_props, cx) {
    if (checking()) return;
    const overlay = props()?.overlay;
    cx.spawn(async () => {
      try {
        const f = focused();
        const args = ["run", "--json", "--bg", "--no-notify", "--rm", "--cwd", f?.cwd || home()];
        if (f?.terminal) args.push("--parent", f.terminal);
        const r = await hc([...args, "--", ...ARGV]);
        if (r.code !== 0) throw new Error(r.stderr || r.stdout);
        const address = JSON.parse(r.stdout).address;
        // The app learns about the terminal a moment after hc returns; peeking earlier fails.
        for (let i = 0; i < 40 && !terminals().some((t) => t.address === address); i++) {
          await exec("sleep", ["0.05"]);
        }
        // Close this overlay before the peek: closing it afterwards hands the keyboard back
        // to the pane underneath. No await between the two, so the peek still runs.
        if (overlay) closeOverlay(overlay);
        run("terminal.peek", { terminal: address });
      } catch (e) {
        if (overlay) closeOverlay(overlay);
        notify({ title: "Float: " + ARGV.join(" "), body: String(e), level: "error" });
      }
    });
  }

  render() { return div(); }
}
