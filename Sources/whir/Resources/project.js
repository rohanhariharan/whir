// Draws a project: its changes, files, history and pull requests. Runs in a
// world of its own, on a page that can't run scripts. Everything from the
// project is put in as text, or escaped first.
(() => {
  const act = (what, value = "") => `whir-doc://act/${what}/${encodeURIComponent(value)}`
  const escape = (text) => text.replace(/[&<>]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" })[c])

  /** An element. Strings among its children are text. */
  function h(name, props = {}, ...children) {
    const element = document.createElement(name)
    for (const [key, value] of Object.entries(props)) {
      if (value === undefined || value === false) continue
      element.setAttribute(key, value === true ? "" : value)
    }
    element.append(...children.flat(Infinity).filter((x) => x !== null && x !== undefined && x !== false))
    return element
  }

  // ------------------------------------------------------------ the page

  let keys = new WeakMap()

  /** Show these blocks. In an update, one whose key hasn't changed is left
      alone, and whatever was at the top of the window stays there. */
  function place(blocks, isUpdate) {
    const article = document.querySelector("article")
    const old = isUpdate ? [...article.children] : []
    if (!isUpdate) article.replaceChildren()
    const byId = new Map(old.map((x) => [x.id, x]))
    const top = old.find((x) => x.getBoundingClientRect().bottom > 0)
    const before = top?.getBoundingClientRect().top, topId = top?.id

    const wanted = blocks.map(({ id, key, make }) => {
      const was = byId.get(id)
      if (was && keys.get(was) === key) return was
      const made = make()
      made.id = id
      keys.set(made, key)
      if (was?.localName === "details") made.open = was.open
      return made
    })
    const keep = new Set(wanted)
    for (const element of old) if (!keep.has(element)) element.remove()
    let next = article.firstElementChild
    for (const element of wanted) {
      if (element === next) next = next.nextElementSibling
      else article.insertBefore(element, next)
    }
    if (!isUpdate) scrollTo({ top: 0, behavior: "instant" })
    const now = topId && before < 0 ? document.getElementById(topId) : null
    if (now) scrollBy({ top: now.getBoundingClientRect().top - before, behavior: "instant" })
  }

  const block = (id, make, key = "") => ({ id, key, make })
  const note = (...words) => h("p", { class: "note-line" }, ...words)

  // ------------------------------------------------------------ patches

  /** git puts names with odd characters in quotes, as C would. */
  function unquote(name) {
    if (!name.startsWith('"')) return name
    const bytes = []
    const encoder = new TextEncoder()
    const simple = { n: 10, t: 9, r: 13, a: 7, b: 8, f: 12, v: 11, '"': 34, "\\": 92 }
    const inner = name.slice(1, name.lastIndexOf('"'))
    for (const [part] of inner.matchAll(/\\[0-7]{3}|\\.|[^\\]+/gs)) {
      if (!part.startsWith("\\")) bytes.push(...encoder.encode(part))
      else if (part.length === 4) bytes.push(parseInt(part.slice(1), 8))
      else bytes.push(simple[part[1]] ?? part.charCodeAt(1))
    }
    return new TextDecoder().decode(new Uint8Array(bytes))
  }
  const side = (text, prefix) => {
    const name = unquote(text.replace(/\t$/, ""))
    return name === "/dev/null" ? null : name.startsWith(prefix) ? name.slice(2) : name
  }

  function parse(patch) {
    const files = []
    for (const text of patch.split(/^(?=diff --git )/m)) {
      if (!text.startsWith("diff --git ")) continue
      const lines = text.split("\n")
      if (lines.at(-1) === "") lines.pop()
      const file = { path: "", from: null, state: "", hunks: [], raw: text, isBinary: false }
      // With no other mention of a name, both halves of the first line match.
      const both = lines[0].slice(11)
      const half = both.startsWith('"') ? /^("(?:\\.|[^"\\])*")/.exec(both)?.[1] ?? both : both.slice(0, (both.length - 1) / 2)
      file.path = side(half, "a/")
      let at = 1
      for (; at < lines.length && !lines[at].startsWith("@@"); at++) {
        const line = lines[at]
        if (line.startsWith("--- ")) file.path = side(line.slice(4), "a/") ?? file.path
        else if (line.startsWith("+++ ")) file.path = side(line.slice(4), "b/") ?? file.path
        else if (line.startsWith("rename from ")) { file.from = unquote(line.slice(12)); file.state = "renamed" }
        else if (line.startsWith("rename to ")) file.path = unquote(line.slice(10))
        else if (line.startsWith("new file")) file.state = "new"
        else if (line.startsWith("deleted file")) file.state = "deleted"
        else if (line.startsWith("new mode ") && !file.state) file.state = line.endsWith("755") ? "can now be run" : "can no longer be run"
        else if (line.startsWith("Binary files ") || line.startsWith("GIT binary patch")) file.isBinary = true
      }
      let hunk, from = 0, to = 0
      for (; at < lines.length; at++) {
        const line = lines[at]
        const head = /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/.exec(line)
        if (head) {
          from = +head[1]
          to = +head[2]
          hunk = { lines: [] }
          file.hunks.push(hunk)
        } else if (hunk && line[0] === "+") hunk.lines.push({ kind: "add", number: to++, text: line.slice(1) })
        else if (hunk && line[0] === "-") hunk.lines.push({ kind: "del", number: from++, text: line.slice(1) })
        else if (hunk && line[0] !== "\\") { hunk.lines.push({ kind: "", number: to++, text: line.slice(1) }); from++ }
      }
      files.push(file)
    }
    return files
  }

  function added({ path, text }) {
    const file = { path, from: null, state: "new", hunks: [], raw: path + "\0" + (text ?? ""), isBinary: text === undefined }
    if (text) {
      const lines = text.split("\n")
      if (lines.at(-1) === "") lines.pop()
      file.hunks.push({ lines: lines.map((line, n) => ({ kind: "add", number: n + 1, text: line })) })
    }
    return file
  }

  // ------------------------------------------------------------ code

  function language(path) {
    const name = path.split("/").pop().toLowerCase()
    const special = { dockerfile: "dockerfile", makefile: "makefile", gemfile: "ruby", rakefile: "ruby", ".zshrc": "bash", ".bashrc": "bash" }
    const found = special[name] ?? (name.includes(".") ? name.split(".").pop() : "")
    return found && markdown.hljs.getLanguage(found) ? found : null
  }

  /** Coloured code, one piece of HTML a line. */
  function colour(text, name) {
    if (!name || text.length > 300000) return escape(text).split("\n")
    const html = markdown.hljs.highlight(text, { language: name, ignoreIllegals: true }).value
    // Colours that run over a line end are closed and opened again.
    const open = []
    return html.split("\n").map((line) => {
      const before = open.join("")
      for (const [tag] of line.matchAll(/<\/?span[^>]*>/g)) tag[1] === "/" ? open.pop() : open.push(tag)
      return before + line + "</span>".repeat(open.length)
    })
  }

  /** Mark characters `from` to `to` in a line of HTML. */
  function mark(html, from, to) {
    let out = "", at = 0, isOpen = false
    for (const [part] of html.matchAll(/<[^>]*>|&[^;]+;|[^<&]/gsu)) {
      if (part[0] === "<") {
        out += isOpen ? "</mark>" + part + "<mark>" : part
        continue
      }
      if (at === from) { out += "<mark>"; isOpen = true }
      if (at === to && isOpen) { out += "</mark>"; isOpen = false }
      out += part
      at += part[0] === "&" ? 1 : part.length
    }
    return (isOpen ? out + "</mark>" : out).replaceAll("<mark></mark>", "")
  }

  /** The part that differs between two lines, if the rest is much the same. */
  function difference(a, b) {
    let start = 0, end = 0
    const most = Math.min(a.length, b.length)
    while (start < most && a[start] === b[start]) start++
    while (end < most - start && a[a.length - 1 - end] === b[b.length - 1 - end]) end++
    // Whole words: half a changed name is harder to read than all of it.
    const word = /[\p{L}\p{N}_]/u
    while (start > 0 && word.test(a[start - 1]) && (word.test(a[start] ?? "") || word.test(b[start] ?? ""))) start--
    while (end > 0 && word.test(a[a.length - end]) && (word.test(a[a.length - end - 1] ?? "") || word.test(b[b.length - end - 1] ?? ""))) end--
    const same = a.slice(0, start).trim().length + a.slice(a.length - end).trim().length
    return same * 2.5 < Math.max(a.trim().length, b.trim().length) ? null : [[start, a.length - end], [start, b.length - end]]
  }

  function code(file) {
    const name = language(file.path)
    let out = ""
    for (const hunk of file.hunks) {
      const { lines } = hunk
      // Lines have been left out here.
      if (out) out += `<div class="gap"></div>`
      const before = lines.filter((x) => x.kind !== "add"), after = lines.filter((x) => x.kind !== "del")
      const old = colour(before.map((x) => x.text).join("\n"), name), fresh = colour(after.map((x) => x.text).join("\n"), name)
      let o = 0, f = 0
      for (const line of lines) {
        if (line.kind === "del") line.html = old[o++]
        else { line.html = fresh[f++]; if (!line.kind) o++ }
      }
      for (let n = 0; n < lines.length;) {
        if (lines[n].kind !== "del") { n++; continue }
        let mid = n
        while (lines[mid]?.kind === "del") mid++
        let end = mid
        while (lines[end]?.kind === "add") end++
        // Lines match up only when as many went as came.
        if (end - mid === mid - n) {
          for (let k = 0; k < mid - n; k++) {
            const a = lines[n + k], b = lines[mid + k]
            if (a.text.length > 2000 || b.text.length > 2000) continue
            const found = difference(a.text, b.text)
            if (!found) continue
            a.html = mark(a.html, ...found[0])
            b.html = mark(b.html, ...found[1])
          }
        }
        n = end
      }
      for (const { kind, number, html } of lines) {
        out += `<div class="line ${kind}" data-n="${number}${kind === "add" ? " +" : kind === "del" ? " −" : "  "}">${html || " "}</div>`
      }
    }
    const box = h("div", { class: "code", "data-path": file.path })
    box.innerHTML = out
    return box
  }

  // ------------------------------------------------------------ files of a change

  const held = new Map()
  const tooLong = 1500

  function title(path) {
    const at = path.replace(/\/$/, "").lastIndexOf("/") + 1
    return [at > 0 && h("span", { class: "folder" }, path.slice(0, at)), h("strong", {}, path.slice(at))]
  }

  function contents(file) {
    if (file.path.endsWith("/")) return note("Another git project.")
    if (file.isBinary) return note(file.state === "new" ? "Too big, or not text." : "Not text, so its changes can't be shown.")
    if (!file.hunks.length) return note(file.state === "new" ? "Empty." : "Its contents are the same.")
    return code(file)
  }

  /** How many lines came and went, where that can be told. */
  function size(files) {
    const sum = (kind) => files.reduce((n, x) => n + x.hunks.reduce((m, y) => m + y.lines.filter((z) => z.kind === kind).length, 0), 0)
    return amount(sum("add"), sum("del"))
  }
  function amount(added, removed) {
    const parts = [added && h("span", { class: "good" }, `+${added.toLocaleString()}`), removed && h("span", { class: "bad" }, `−${removed.toLocaleString()}`)].filter(Boolean)
    return parts.length ? h("span", { class: "amount" }, parts.flatMap((x, n) => (n ? [" ", x] : [x]))) : null
  }
  const about = (file) => [
    file.state && [" ", h("span", { class: "state " + file.state }, file.state)],
    file.staged && [" ", h("span", { class: "state" }, file.staged)],
    " ", size([file]),
  ]

  function changed(files, isCut) {
    held.clear()
    const blocks = []
    if (files.length > 1) {
      blocks.push(block("list", () => h("ul", { class: "jump" }, files.map((file) =>
        h("li", {}, h("a", { href: act("jump", file.path) }, title(file.path)), about(file)))),
      JSON.stringify(files.map((x) => [x.path, x.state, x.staged, size([x])?.textContent]))))
    }
    let budget = 12000
    for (const file of files) {
      const length = file.hunks.reduce((sum, x) => sum + x.lines.length, 0)
      const isHeld = length > tooLong || (budget -= length) < 0
      if (isHeld) held.set(file.path, file)
      blocks.push(block("file:" + file.path, () => h("details", { class: "file", open: file.state !== "deleted" },
        h("summary", {}, h("span", { class: "name" }, title(file.path)),
          file.state && [" ", h("span", { class: "state " + file.state }, file.from ? `renamed from ${file.from}` : file.state)], files.length === 1 && [" ", size([file])]),
        isHeld ? note(h("a", { href: act("expand", file.path) }, `Show all ${length.toLocaleString()} lines`)) : contents(file)),
      file.raw + file.state + isHeld))
    }
    if (isCut) blocks.push(block("cut", () => note("There is more than can be shown here.")))
    return blocks
  }

  // ------------------------------------------------------------ dates and lists

  function ago(time) {
    const seconds = Math.max(0, Date.now() / 1000 - time)
    const steps = [[60, "second", 1], [3600, "minute", 60], [86400, "hour", 3600], [86400 * 14, "day", 86400]]
    for (const [limit, unit, size] of steps) {
      if (seconds < limit) return unit === "second" ? "just now" : new Intl.RelativeTimeFormat("en").format(-Math.round(seconds / size), unit)
    }
    return new Date(time * 1000).toLocaleDateString("en", { day: "numeric", month: "short", year: "numeric" })
  }

  const row = (link, name, ...about) => h("li", {}, h("a", { href: link }, name), h("div", { class: "about" }, about))
  const apart = (words) => words.filter(Boolean).flatMap((x, n) => (n ? [" · ", x] : [x]))

  function outcomes(list) {
    const bad = ["FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"], good = ["SUCCESS", "NEUTRAL"]
    return (list ?? []).map((x) => {
      const state = x.conclusion || x.state || x.status || ""
      return { name: x.name ?? x.context ?? "check", word: bad.includes(state) ? "failed" : good.includes(state) ? "passed" : state === "SKIPPED" ? "skipped" : "running" }
    })
  }
  function checks(list) {
    const all = outcomes(list), failed = all.filter((x) => x.word === "failed")
    if (failed.length) return h("span", { class: "bad" }, "Failing: " + failed.map((x) => x.name).join(", "))
    if (!all.length) return null
    return all.some((x) => x.word === "running") ? h("span", { class: "busy" }, "Checks running") : h("span", { class: "good" }, "Checks passed")
  }
  /** The branches and tags at a commit. */
  const names = (refs) => refs.length ? h("span", { class: "refs" }, refs.map((x) => x.replace(/^HEAD -> /, "").replace(/^tag: /, "tag ")).join(", ")) : null
  const review = { APPROVED: "Approved", CHANGES_REQUESTED: "Changes requested" }
  const person = (x) => x?.name || x?.login || "someone"

  // ------------------------------------------------------------ the tree

  /** Folders you opened or closed, and files whose changes you asked for. */
  const folds = new Map(), shownDiffs = new Set()
  document.addEventListener("toggle", (event) => {
    const path = event.target.dataset?.path
    if (path) folds.set(path, event.target.open)
  }, true)

  function diff(file) {
    const size = file.hunks.reduce((sum, x) => sum + x.lines.length, 0)
    return h("div", { class: "file diff" }, size > tooLong
      ? note(h("a", { href: act("expand", file.path) }, `Show all ${size.toLocaleString()} lines`)) : contents(file))
  }

  function filesOf({ patch, untracked, conflicts, staged = {} }) {
    const clash = new Set(conflicts)
    const files = [...parse(patch), ...untracked.map(added)]
    for (const file of files) {
      file.staged = Object.hasOwn(staged, file.path) && staged[file.path]
      if (clash.has(file.path)) file.state = "conflict"
    }
    return files.sort((a, b) => clash.has(b.path) - clash.has(a.path) || (a.path < b.path ? -1 : a.path > b.path ? 1 : 0))
  }

  // ------------------------------------------------------------ screens

  const screens = {
    changes(data) {
      const { base, branch, upstream, ahead, behind, operation, last, stashes, isCut } = data
      const files = filesOf(data)
      const where = !base && upstream && (!ahead && !behind ? `level with ${upstream}`
        : [ahead && `${ahead} to push to`, behind && `${behind} to pull from`].filter(Boolean).join(" and ") + " " + upstream)
      return [
        block("about", () => note(
          base ? [files.length ? "Changed since " : "Nothing has changed since ", h("strong", {}, base), ". ", h("a", { href: act("base") }, "Only what isn’t committed")]
            : [files.length ? "Not committed yet" : "Everything is committed", branch && " on ", branch && h("strong", {}, branch)],
          files.length > 0 && [" ", size(files)], where && [" · ", where],
        ), [base, branch, !files.length, size(files)?.textContent, where].join("\0")),
        ...(operation ? [block("operation", () => note(h("span", { class: "busy" }, `${operation} in progress`),
          data.conflicts.length > 0 && ". Fix the conflicts below to go on."), operation + data.conflicts.length)] : []),
        ...(last && !base ? [block("last", () => note("Last commit: ",
          h("a", { href: act("commit", last.id) }, last.message.split("\n")[0] || "(no message)"), " · ", last.author, " · ", ago(last.time)), last.id + ago(last.time))] : []),
        ...changed(files, isCut),
        ...(stashes.length && !base ? [
          block("stash-name", () => h("h2", {}, "Stashed")),
          block("stashes", () => h("ul", { class: "rows" }, stashes.map((x) => row(act("commit", x.id), x.message.split("\n")[0], ago(x.time)))),
            stashes.map((x) => x.id + ago(x.time)).join()),
        ] : []),
      ]
    },

    files({ name: project, paths, changes, isCut }) {
      const files = new Map(filesOf(changes).map((x) => [x.path, x]))
      held.clear()
      for (const file of files.values()) held.set(file.path, file)
      // Deleted files still have a place, and changes to see.
      const all = [...new Set([...paths, ...files.keys()])]
      if (!all.length) return [block("none", () => note("No files yet."))]
      const root = { folders: new Map(), files: [] }
      for (const path of all) {
        const parts = path.split("/")
        const name = parts.pop()
        let at = root
        for (const part of parts) {
          if (!at.folders.has(part)) at.folders.set(part, { folders: new Map(), files: [] })
          at = at.folders.get(part)
        }
        if (name) at.files.push([name, path])
      }
      const touched = new Set()
      for (const path of files.keys()) for (let at = path.lastIndexOf("/"); at > 0; at = path.lastIndexOf("/", at - 1)) touched.add(path.slice(0, at))
      const isSmall = all.length <= 300
      const order = new Intl.Collator("en", { numeric: true }).compare
      const draw = (node, prefix) => h("ul", {}, [
        ...[...node.folders].map(([name, inner]) => [name, () => {
          const path = prefix + name
          return h("li", {}, h("details", { "data-path": path, open: folds.get(path) ?? (isSmall || touched.has(path)) },
            h("summary", { class: touched.has(path) && "touched" }, name), draw(inner, path + "/")))
        }]),
        ...node.files.map(([name, path]) => [name, () => {
          const file = files.get(path)
          const isGone = file?.state === "deleted"
          const link = act(isGone ? "diff" : "file", path)
          return h("li", { "data-file": path }, h("a", { href: link, class: file && "touched" + (isGone ? " gone" : "") }, name),
            file && [" ", h("a", { class: "changes", href: act("diff", path), title: "Show what changed" }, about(file).slice(0, 2), " ", size([file]) ?? (file.state ? "" : "changed"))],
            file && shownDiffs.has(path) && diff(file))
        }]),
      ].sort(([a], [b]) => order(a, b)).map(([, make]) => make()))
      return [
        block("tree", () => h("div", { class: "tree" }, h("div", { class: "root" }, project), draw(root, "")),
          JSON.stringify([paths, [...files.values()].map((x) => [x.path, x.raw, x.state, x.staged])])),
        ...(isCut ? [block("cut", () => note("There are more files than can be shown here."))] : []),
      ]
    },

    file({ path, text, address, isPicture }) {
      return [block("body", () => {
        if (isPicture) return h("img", { src: address, alt: path })
        const lines = colour(text.replace(/\n$/, ""), language(path))
        const box = h("div", { class: "code" })
        box.innerHTML = lines.map((html, n) => `<div class="line" data-n="${n + 1}">${html || " "}</div>`).join("")
        return box
      }, text + address)]
    },

    history({ commits, hasMore, unpushed, branch }) {
      if (!commits.length) return [block("none", () => note("Nothing has been committed yet."))]
      const local = new Set(unpushed)
      return [
        ...(branch ? [block("branch", () => h("h1", {}, branch))] : []),
        block("commits", () => h("ul", { class: "rows" }, commits.map((x) =>
          row(act("commit", x.id), x.message.split("\n")[0] || "(no message)", apart([
            names(x.refs), x.author, ago(x.time), h("code", {}, x.short), amount(x.added, x.removed),
            x.parents.length > 1 && "Merge", local.has(x.id) && h("span", { class: "busy" }, "Not pushed"),
          ])))),
        commits.map((x) => x.id + ago(x.time) + x.refs + local.has(x.id)).join()),
        ...(hasMore ? [block("more", () => note(h("a", { href: act("older") }, "Show older commits")))] : []),
      ]
    },

    branches({ branches }) {
      if (!branches.length) return [block("none", () => note("Nothing has been committed yet."))]
      return [block("branches", () => h("ul", { class: "rows" }, branches.map((x) =>
        row(act("branch", x.name), x.name, apart([
          x.isCurrent && h("span", { class: "good" }, "You are here"), x.subject, x.author, ago(x.time),
          !x.upstream ? null : x.track === "gone" ? h("span", { class: "bad" }, `${x.upstream} is gone`)
            : x.track ? h("span", { class: "busy" }, x.track.replace(/ahead (\d+)/, "$1 to push").replace(/behind (\d+)/, "$1 to pull")) : `Level with ${x.upstream}`,
        ])))), JSON.stringify(branches) + ago(branches[0].time))]
    },

    commit({ id, author, time, message, parents, refs, patch, isCut }) {
      const [subject, ...rest] = message.trim().split("\n")
      const body = rest.join("\n").trim()
      const files = parse(patch)
      return [
        block("title", () => h("h1", {}, subject || "(no message)")),
        block("about", () => note(apart([
          names(refs), author, `${new Date(time * 1000).toLocaleString("en", { dateStyle: "medium", timeStyle: "short" })} (${ago(time)})`, size(files),
        ]), h("br"), h("code", {}, id), parents.length > 0 && [
          parents.length > 1 ? " merges " : " after ", parents.map((x, n) => [n > 0 && " and ", h("a", { href: act("commit", x) }, h("code", {}, x.slice(0, 7)))]),
        ])),
        ...(body ? [block("message", () => h("p", { class: "message" }, body))] : []),
        ...changed(files, isCut),
      ]
    },

    pulls({ pulls, me }) {
      if (!pulls.length) return [block("none", () => note("No pull requests are open."))]
      const asked = (x) => me && x.reviewRequests?.some((r) => r.login === me)
      const groups = [
        ["Waiting for your review", pulls.filter(asked)],
        ["Yours", pulls.filter((x) => !asked(x) && me && x.author?.login === me)],
        ["Other people’s", pulls.filter((x) => !asked(x) && !(me && x.author?.login === me))],
      ].filter(([, list]) => list.length)
      return groups.flatMap(([name, list], n) => [
        ...(groups.length > 1 ? [block("group:" + n, () => h("h2", {}, name), name)] : []),
        block("pulls:" + n, () => h("ul", { class: "rows" }, list.map((x) => row(act("pull", x.number), x.title, apart([
          `#${x.number}`, person(x.author), ago(Date.parse(x.updatedAt) / 1000), x.isDraft && "Draft", amount(x.additions, x.deletions), review[x.reviewDecision],
          checks(x.statusCheckRollup),
        ])))), JSON.stringify(list)),
      ])
    },

    pull(x) {
      const files = parse(x.patch ?? "")
      const reviews = [
        ...(x.latestReviews ?? []).map((r) => `${person(r.author)} ${{ APPROVED: "approved", CHANGES_REQUESTED: "asked for changes", DISMISSED: "had a review dismissed" }[r.state] ?? "commented"}`),
        ...(x.reviewRequests ?? []).map((r) => `waiting for ${r.name || r.login || r.slug || "a team"}`),
      ].join(", ")
      const results = outcomes(x.statusCheckRollup)
      const state = { MERGED: "Merged", CLOSED: "Closed" }[x.state] ?? (x.isDraft ? "Draft" : null)
      return [
        block("title", () => h("h1", {}, x.title)),
        block("about", () => note(apart([
          `#${x.number}`, person(x.author), h("span", {}, h("code", {}, x.headRefName), " into ", h("code", {}, x.baseRefName)),
          state, (x.labels ?? []).map((l) => l.name).join(", "), size(files), review[x.reviewDecision],
          x.mergeable === "CONFLICTING" && h("span", { class: "bad" }, "Has conflicts"), h("a", { href: x.url }, "Open on GitHub"),
        ]))),
        ...(reviews ? [block("reviews", () => note("Reviews: ", reviews))] : []),
        ...(results.length ? [block("checks", () => note("Checks: ", results.flatMap((r, n) => [
          n > 0 && ", ", h("span", { class: { failed: "bad", passed: "good", running: "busy" }[r.word] }, `${r.name} ${r.word}`)])))] : []),
        ...(x.body?.trim() ? [block("body", () => h("section", { class: "words" }, reader.remote(x.body, x.url)), x.body)] : []),
        ...((x.comments ?? []).length ? [block("comments", () => h("section", { class: "words" }, h("h2", {}, "Comments"), x.comments.map((c) =>
          [h("p", { class: "about" }, h("strong", {}, person(c.author)), " · ", ago(Date.parse(c.createdAt) / 1000)), reader.remote(c.body ?? "", x.url)])))] : []),
        ...changed(files),
        ...(x.patchProblem ? [block("problem", () => note(x.patchProblem))] : []),
      ]
    },

    /** Something in the way, and what to do about it. */
    message({ picture, title, text, link, button }) {
      return [block("message-box", () => h("div", { class: "center" },
        picture === "github" && mascot(), title && h("h1", {}, title), text && h("p", {}, text),
        button && h("a", { class: "button", href: act(link) }, button)))]
    },
  }

  /** GitHub's mark. */
  function mascot() {
    const space = "http://www.w3.org/2000/svg"
    const svg = document.createElementNS(space, "svg")
    svg.setAttribute("viewBox", "0 0 16 16")
    svg.setAttribute("aria-hidden", "true")
    const path = document.createElementNS(space, "path")
    path.setAttribute("d", "M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27s1.36.09 2 .27c1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.01 8.01 0 0 0 16 8c0-4.42-3.58-8-8-8Z")
    svg.append(path)
    return svg
  }

  // ------------------------------------------------------------ comments

  /** What you wrote, oldest first: {id, path, kind, number, text, place, words},
      and `draft` while one is being written. */
  let notes = [], where = "", nextNote = 1, people = []
  const say = (message) => webkit.messageHandlers.whir.postMessage({ notes: notes.filter((x) => x.words).map(({ draft, ...x }) => x), ...message })
  const kindOf = (line) => line.classList.contains("add") ? "add" : line.classList.contains("del") ? "del" : ""

  /** Put each beside its line, wherever that is now. */
  function attach() {
    const active = document.activeElement?.closest?.(".comment")?.dataset.note
    for (const old of document.querySelectorAll(".comment")) old.remove()
    for (const box of document.querySelectorAll(".code[data-path]")) {
      const here = notes.filter((x) => x.path === box.dataset.path && x.place === where)
      if (!here.length) continue
      const lines = [...box.querySelectorAll(".line")]
      for (const note of here) {
        const same = lines.filter((x) => kindOf(x) === note.kind && x.textContent === note.text)
        const away = (x) => Math.abs(parseInt(x.dataset.n) - note.number)
        const line = same.sort((a, b) => away(a) - away(b))[0]
        if (line) note.number = parseInt(line.dataset.n)
        const made = card(note, !line)
        // After any that are there already.
        let after = line
        while (after?.nextElementSibling?.classList.contains("comment")) after = after.nextElementSibling
        after ? after.after(made) : box.prepend(made)
      }
    }
    if (active) document.querySelector(`.comment[data-note="${active}"] textarea`)?.focus({ preventScroll: true })
    bar()
  }

  const button = (words, act) => {
    const made = h("button", { type: "button" }, words)
    made.addEventListener("click", act)
    return made
  }

  function card(note, isLost) {
    const old = isLost && h("p", { class: "lost" }, "That line has changed. It was: ", h("code", {}, note.text.trim()))
    if (note.draft === undefined) {
      return h("div", { class: "comment", "data-note": note.id }, old, h("p", {}, note.words), h("div", { class: "choices" },
        button("Edit", () => { note.draft = note.words; attach(); write(note) }), button("Delete", () => drop(note))))
    }
    const field = h("textarea", { rows: 3, placeholder: "What should change?", "aria-label": "Comment" })
    field.value = note.draft
    const save = () => {
      const words = field.value.trim()
      if (!words) return cancel()
      note.words = words
      delete note.draft
      attach()
      say()
    }
    const cancel = () => {
      delete note.draft
      note.words ? attach() : drop(note)
    }
    field.addEventListener("input", () => { note.draft = field.value })
    field.addEventListener("keydown", (event) => {
      if (event.key === "Escape") { event.preventDefault(); cancel() }
      if (event.key === "Enter" && event.metaKey) { event.preventDefault(); save() }
    })
    return h("div", { class: "comment", "data-note": note.id }, old, field, h("div", { class: "choices" }, button("Save", save), button("Cancel", cancel)))
  }

  const write = (note) => document.querySelector(`.comment[data-note="${note.id}"] textarea`)?.focus()
  function drop(note) {
    notes = notes.filter((x) => x !== note)
    attach()
    say()
  }

  /** At the foot of the page while there is anything to send. */
  function bar() {
    document.querySelector("footer")?.remove()
    if (!notes.some((x) => x.words)) return
    const send = (person) => button(`Send Comments to ${person.name}`, () => say({ send: person.pane }))
    document.body.append(h("footer", {}, people.length ? people.map(send) : h("span", {}, "No agent is running in this project."),
      button("Copy Comments", () => say({ copy: true }))))
  }

  // One button for every line: it goes to the one under the pointer.
  const plus = button("", () => {
    const line = plus.parentElement, path = line.closest(".code").dataset.path
    const { number, kind } = { number: parseInt(line.dataset.n), kind: kindOf(line) }
    plus.remove()
    const note = { id: nextNote++, path, kind, number, text: line.textContent, place: where, words: "", draft: "" }
    notes.push(note)
    attach()
    write(note)
  })
  plus.className = "plus"
  plus.setAttribute("aria-label", "Comment on this line")
  document.addEventListener("mouseover", (event) => {
    const line = event.target.closest?.(".code[data-path] .line")
    if (line ? line !== plus.parentElement : plus.parentElement) line ? line.prepend(plus) : plus.remove()
  })

  const entry = (path) => document.querySelector(`li[data-file="${CSS.escape(path)}"]`)

  globalThis.project = {
    show(name, data, isUpdate) {
      if (!isUpdate) keys = new WeakMap()
      document.documentElement.className = name
      where = name === "commit" ? `commit ${data.short}` : name === "pull" ? `pull request #${data.number}` : ""
      place(screens[name](data), isUpdate)
      attach()
    },
    reviewers(list) {
      people = list
      bar()
    },
    restore(list) {
      notes = list
      nextNote = Math.max(0, ...list.map((x) => x.id)) + 1
      attach()
      say()
    },
    sent() {
      notes = notes.filter((x) => !x.words)
      attach()
      say()
    },
    expand(path) {
      const file = held.get(path)
      const place = document.getElementById("file:" + path) ?? entry(path)?.querySelector(".diff")
      if (file) place?.querySelector(".note-line")?.replaceWith(contents(file))
      attach()
    },
    /** Show or hide a file's changes in the tree. */
    toggle(path) {
      const at = entry(path), file = held.get(path)
      if (!at || !file) return
      const open = at.querySelector(".diff")
      open ? shownDiffs.delete(path) : shownDiffs.add(path)
      open ? open.remove() : at.append(diff(file))
      attach()
    },
    jump(path) {
      const target = document.getElementById("file:" + path)
      if (target) { target.open = true; target.scrollIntoView() }
    },
  }
})()
