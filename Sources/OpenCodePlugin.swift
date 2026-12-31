import Foundation

/// The plugin that lets OpenCode report its turns and questions to Caps Pulse.
/// OpenCode loads it from the plugins folder in its config directory.
enum OpenCodePlugin {
    static let marker = "CapsPulse OpenCode plugin"
    static let source = #"""
    // CapsPulse OpenCode plugin
    // Reports turn, permission and form activity to Caps Pulse through small
    // marker files. Only event metadata is read; prompts and answers never are.
    import { mkdirSync, readdirSync, unlinkSync, writeFileSync } from "node:fs"
    import { homedir } from "node:os"
    import { join } from "node:path"

    const sessions = join(homedir(), "Library/Application Support/Caps Pulse/sessions")
    const prefix = "opencode_"
    const types = [
      "session.created",
      "session.deleted",
      "session.execution.started",
      "session.execution.succeeded",
      "session.execution.failed",
      "session.execution.interrupted",
      "permission.asked",
      "permission.replied",
      "form.created",
      "form.replied",
      "form.cancelled",
    ]

    export default {
      id: "caps-pulse",
      setup(ctx) {
        // Markers left from a previous run would otherwise look like live work.
        try {
          for (const name of readdirSync(sessions)) {
            if (name.startsWith(prefix)) unlinkSync(join(sessions, name))
          }
        } catch {}

        const controller = new AbortController()
        const running = new Set()
        const started = new Set()
        const children = new Set() // sessions started by another session
        const pending = new Map()  // session -> ids of open permissions and forms

        const path = (sessionID) => {
          const safe = String(sessionID).replace(/[^A-Za-z0-9-]/g, "").slice(0, 100)
          return safe ? join(sessions, prefix + safe) : ""
        }

        const write = (sessionID, state) => {
          if (children.has(sessionID)) return
          const file = path(sessionID)
          if (!file) return
          try {
            mkdirSync(sessions, { recursive: true })
            writeFileSync(file, state)
          } catch {}
        }

        const remove = (sessionID) => {
          if (children.has(sessionID)) return
          const file = path(sessionID)
          if (!file) return
          try { unlinkSync(file) } catch {}
        }

        const forget = (sessionID) => {
          running.delete(sessionID)
          started.delete(sessionID)
          pending.delete(sessionID)
        }

        // An open question comes first, then a running turn, then an unseen
        // finished turn.
        const settle = (sessionID) => {
          if (children.has(sessionID)) return
          const waiting = pending.get(sessionID)
          if (waiting && waiting.size > 0) {
            write(sessionID, "asking")
            return
          }
          pending.delete(sessionID)
          if (running.has(sessionID)) write(sessionID, "working")
          else if (started.has(sessionID)) write(sessionID, "finished")
          else remove(sessionID)
        }

        const ask = (sessionID, requestID) => {
          if (children.has(sessionID)) return
          if (!pending.has(sessionID)) pending.set(sessionID, new Set())
          pending.get(sessionID).add(requestID)
          write(sessionID, "asking")
        }

        const answer = (sessionID, requestID) => {
          if (children.has(sessionID)) return
          pending.get(sessionID)?.delete(requestID)
          settle(sessionID)
        }

        const finish = (sessionID) => {
          running.delete(sessionID)
          pending.delete(sessionID)
          write(sessionID, "finished")
        }

        const handle = (event) => {
          const data = event?.data ?? event?.properties ?? {}
          switch (event?.type) {
            case "session.created": {
              const sessionID = data.sessionID ?? data.session?.id ?? data.id
              const parentID = data.parentID ?? data.session?.parentID
              if (sessionID && parentID) children.add(sessionID)
              return
            }
            case "session.deleted": {
              const sessionID = data.sessionID ?? data.session?.id ?? data.id
              if (!sessionID) return
              forget(sessionID)
              children.delete(sessionID)
              remove(sessionID)
              return
            }
            case "session.execution.started": {
              const sessionID = data.sessionID
              if (!sessionID || children.has(sessionID)) return
              started.add(sessionID)
              running.add(sessionID)
              settle(sessionID)
              return
            }
            case "session.execution.succeeded":
            case "session.execution.failed": {
              const sessionID = data.sessionID
              if (!sessionID) return
              finish(sessionID)
              return
            }
            case "session.execution.interrupted": {
              const sessionID = data.sessionID
              if (!sessionID) return
              forget(sessionID)
              remove(sessionID)
              return
            }
            case "permission.asked": {
              if (!data.sessionID) return
              ask(data.sessionID, data.id ?? data.requestID)
              return
            }
            case "permission.replied": {
              if (!data.sessionID) return
              answer(data.sessionID, data.requestID ?? data.id)
              return
            }
            case "form.created": {
              const form = data.form ?? data
              const sessionID = form.sessionID ?? data.sessionID
              if (!sessionID) return
              ask(sessionID, form.id ?? data.id)
              return
            }
            case "form.replied":
            case "form.cancelled": {
              const sessionID = data.sessionID ?? data.form?.sessionID
              if (!sessionID) return
              answer(sessionID, data.id ?? data.form?.id)
              return
            }
          }
        }

        const listen = async () => {
          try {
            const events = ctx.event.subscribe({ types, signal: controller.signal })
            for await (const event of events) {
              try { handle(event) } catch {}
            }
          } catch {}
        }
        listen()
        return () => controller.abort()
      },
    }
    """#
}
