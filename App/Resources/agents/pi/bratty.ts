// bratty-managed
// Tells Bratty what pi is doing (OSC 7501): working, done, gone. Installed by Bratty; uninstall it
// from Bratty's menu. Silent when pi's output isn't a terminal.
export default function (pi: any) {
  const report = (state: "working" | "done" | "clear") => {
    if (process.stdout.isTTY) process.stdout.write(`\x1b]7501;state=${state}:app=pi\x1b\\`);
  };
  pi.on("agent_start", async () => report("working"));
  pi.on("agent_settled", async () => report("done"));
  pi.on("session_shutdown", async () => report("clear"));
}
