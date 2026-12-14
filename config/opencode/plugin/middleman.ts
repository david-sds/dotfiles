// Mirrors Claude's tmux-middleman hooks for OpenCode.
//
// Every state calls the same entry point the Claude hooks use:
//
//   bash ~/.config/tmux/scripts/tmux-middleman.sh hook <state>
//
// which sets @agent_state / @agent_box on the pane, and no-ops outside the tmux
// session "middleman". States: working ~, done ., asking ?, waiting !.
//
// OpenCode events (2.5):
//   session.execution.started          turn began             -> working
//   session.step.started / tool.*      still working          -> working
//   permission.asked (not question)    approval box           -> waiting
//   session.tool.input.started
//        name=question                 multiple-choice box    -> asking
//   permission.asked action=question   multiple-choice box    -> asking
//   permission.replied                 box answered           -> working
//   session.execution.succeeded/
//            failed / interrupted      turn ended             -> done
//
// OpenCode emits permission.asked even when it auto-approves (autoaccept), and
// replies within milliseconds. Painting "waiting" on every asked would blink
// ! on each tool call, so asked is debounced: the box is only painted if it is
// still unanswered after DEBOUNCE_MS. A real box outlives the timer.
//
// Only acts when the pane was started by tmux-middleman (MIDDLEMAN_HOOKS=1) and
// reads the pane's own TMUX_PANE, so a shared OpenCode server never paints
// another window. middleman runs opencode with --standalone for the same reason.

import { spawn } from "node:child_process"

const HOOK = `${process.env.HOME}/.config/tmux/scripts/tmux-middleman.sh`
const DEBOUNCE_MS = 400

type Pending = {
  action?: string
  timer?: ReturnType<typeof setTimeout>
}

const pending = new Map<string, Pending>()

// Hooks run one at a time and in event order: two parallel `tmux set` calls
// could interleave (a "working" clearing the box an "asking" just set).
let chain: Promise<void> = Promise.resolve()

const run = (state: string) =>
  new Promise<void>((resolve) => {
    const child = spawn("bash", [HOOK, "hook", state], { stdio: "ignore" })
    child.on("error", () => resolve())
    child.on("exit", () => resolve())
  })

const fire = (state: "working" | "done" | "asking" | "waiting") => {
  chain = chain.then(() => run(state)).catch(() => {})
}

const onEvent = (event: any) => {
  const data = event?.data ?? {}
  switch (event.type) {
    case "session.execution.started":
    case "session.step.started":
    case "session.tool.success":
    case "session.tool.failed":
      return fire("working")
    case "session.tool.input.started":
      if (data.name === "question") return fire("asking")
      return
    case "session.execution.succeeded":
    case "session.execution.failed":
    case "session.execution.interrupted":
      return fire("done")
    case "permission.asked": {
      if (!data.id) return
      const request: Pending = { action: data.action }
      request.timer = setTimeout(() => {
        if (pending.get(data.id) !== request) return
        pending.delete(data.id)
        fire(data.action === "question" ? "asking" : "waiting")
      }, DEBOUNCE_MS)
      pending.set(data.id, request)
      return
    }
    case "permission.replied": {
      const request = data.requestID ? pending.get(data.requestID) : undefined
      if (data.requestID) pending.delete(data.requestID)
      if (request?.timer) clearTimeout(request.timer)
      // The question box is still open after its permission reply; keep asking.
      return fire(request?.action === "question" ? "asking" : "working")
    }
  }
}

export default {
  id: "middleman",
  async setup(ctx: any) {
    if (process.env.MIDDLEMAN_HOOKS !== "1") return
    const controller = new AbortController()
    void (async () => {
      for await (const event of ctx.event.subscribe({
        signal: controller.signal,
        types: [
          "session.execution.started",
          "session.execution.succeeded",
          "session.execution.failed",
          "session.execution.interrupted",
          "session.step.started",
          "session.tool.input.started",
          "session.tool.success",
          "session.tool.failed",
          "permission.asked",
          "permission.replied",
        ],
      })) {
        try {
          onEvent(event)
        } catch {}
      }
    })()
    return () => controller.abort()
  },
}
