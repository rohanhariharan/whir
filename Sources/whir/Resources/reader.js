// Turns Markdown into the page you read. Runs in a world of its own: the page
// itself can't run scripts at all. A document may come from anywhere, so only
// what is listed here gets from it onto the page.
(() => {
  const any = ["title", "align"]
  const allowed = {
    a: ["href"], abbr: [], b: [], blockquote: [], br: [], caption: [], center: [], cite: [], code: ["class"], dd: [], del: [],
    details: ["open"], div: [], dl: [], dt: [], em: [], figcaption: [], figure: [], h1: [], h2: [], h3: [], h4: [], h5: [],
    h6: [], hr: [], i: [], img: ["src", "alt", "width", "height"], input: ["checked"], ins: [], kbd: [], li: [], mark: [],
    ol: ["start"], p: [], pre: [], q: [], s: [], samp: [], small: [], span: [], strong: [], sub: [], summary: [], sup: [],
    table: [], tbody: [], td: ["colspan", "rowspan"], tfoot: [], th: ["colspan", "rowspan"], thead: [], tr: [], u: [], ul: [],
    var: [],
  }
  // Gone with everything in them. Any other tag goes, and its words stay.
  const dropped = new Set([
    "script", "style", "template", "iframe", "object", "embed", "svg", "math", "select", "textarea", "button", "noscript",
    "head", "title", "audio", "video", "canvas",
  ])

  let base = "", article, keys = []
  /** The text came from the web, so it may not point at files here. */
  let isRemote = false
  const kinds = () => isRemote ? ["http:", "https:", "mailto:"] : ["http:", "https:", "mailto:", "file:", "whir-doc:"]

  const resolve = (address) => {
    address = address.trim()
    // Half an address, which here would mean a file.
    if (/^[\\/]{2}/.test(address)) address = "https:" + address
    // `main.swift:12` is a line in a file, not a kind of address.
    if (/^[^/?#:]+\.\w+(?::\d+)+$/.test(address)) address = "./" + address
    try { return new URL(address, base) } catch { return null }
  }
  // Files are asked for through Whir, which decides what may be opened.
  const local = (url) => {
    if (url.protocol !== "file:") return url
    return new URL("whir-doc://doc" + url.pathname + url.hash)
  }

  function clean(node, into) {
    for (const child of node.childNodes) {
      if (child.nodeType === Node.TEXT_NODE) { into.append(child.data); continue }
      if (child.nodeType !== Node.ELEMENT_NODE) continue
      const name = child.localName
      if (dropped.has(name)) continue
      const attributes = Object.hasOwn(allowed, name) ? allowed[name] : null
      if (!attributes) { clean(child, into); continue }
      if (name === "input" && child.getAttribute("type") !== "checkbox") continue

      const copy = document.createElement(name)
      for (const key of [...attributes, ...any]) {
        if (child.hasAttribute(key)) copy.setAttribute(key, child.getAttribute(key))
      }
      if (name === "a") link(copy)
      if (name === "input") { copy.type = "checkbox"; copy.disabled = true }
      if (name === "code") {
        const language = /(?:^| )(language-\S+)/.exec(copy.className)
        copy.removeAttribute("class")
        if (language) copy.className = language[1]
      }
      if (name === "img") { into.append(picture(copy)); continue }
      clean(child, copy)
      if (name === "a" && copy.href && !copy.title) {
        // Say where it goes, unless the text already does.
        const place = copy.protocol === "whir-doc:" ? decodeURI(copy.pathname + copy.hash) : copy.href
        if (copy.textContent !== place) copy.title = place
      }
      into.append(copy)
    }
  }

  function link(element) {
    const address = element.getAttribute("href")
    if (address === null) return
    const url = resolve(address)
    if (url && kinds().includes(url.protocol)) element.href = local(url).href
    else element.removeAttribute("href")
  }

  /** Only pictures already on this Mac are shown: fetching one would tell its
      server that you opened this. Others become a link to it. */
  function picture(image) {
    const address = image.getAttribute("src") ?? ""
    const url = resolve(address)
    if (url?.protocol === "data:" && /^data:image\//i.test(address.trim())) return image
    if (url && !isRemote && ["file:", "whir-doc:"].includes(url.protocol)) { image.src = local(url).href; return image }
    const words = image.alt || (url ? decodeURI(url.pathname.split("/").pop() || url.host) : "picture")
    if (!url || !["http:", "https:"].includes(url.protocol)) return document.createTextNode(words)
    const instead = document.createElement("a")
    instead.href = instead.title = url.href
    instead.textContent = words
    return instead
  }

  function blocks(text) {
    // Settings at the top of a file, as skills and site generators have them.
    const front = /^---\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)/.exec(text)
    let html = ""
    if (front) {
      text = text.slice(front[0].length)
      const code = document.createElement("code")
      code.className = "language-yaml"
      code.textContent = front[1]
      html = `<pre>${code.outerHTML}</pre>`
    }
    html += markdown.toHTML(text)
    // Parsed in a document that is never shown, where nothing runs or loads.
    const whole = document.createElement("div")
    clean(new DOMParser().parseFromString(html, "text/html").body, whole)
    const list = []
    for (const node of [...whole.childNodes]) {
      if (node.nodeType === Node.TEXT_NODE && !node.data.trim()) continue
      if (node.nodeType === Node.ELEMENT_NODE && /^(?:h[1-6]|p|pre|ul|ol|dl|table|blockquote|hr|div|details|figure|center)$/.test(node.localName)) {
        list.push(node)
      } else {
        const box = document.createElement("div")
        box.append(node)
        list.push(box)
      }
    }
    return list
  }

  /** What needs the finished text: colours, callouts, and tables that scroll. */
  function dress(block) {
    for (const code of block.querySelectorAll("pre > code")) {
      const name = /^language-(\S+)$/.exec(code.className)?.[1].toLowerCase()
      if (!name || code.textContent.length > 200000 || !markdown.hljs.getLanguage(name)) continue
      code.innerHTML = markdown.hljs.highlight(code.textContent, { language: name, ignoreIllegals: true }).value
    }
    for (const quote of [block, ...block.querySelectorAll("blockquote")].filter((x) => x.localName === "blockquote")) {
      const first = quote.querySelector(":scope > p")?.firstChild
      const kind = first?.nodeType === Node.TEXT_NODE && /^\[!(note|tip|important|warning|caution)\]\s*/i.exec(first.data)
      if (!kind) continue
      first.data = first.data.slice(kind[0].length)
      const label = document.createElement("strong")
      label.textContent = kind[1][0].toUpperCase() + kind[1].slice(1).toLowerCase()
      quote.className = kind[1].toLowerCase()
      quote.prepend(label)
    }
    for (const box of block.querySelectorAll("li > input, li > p > input")) box.closest("li").className = "task"
    const tables = block.localName === "table" ? [block] : [...block.querySelectorAll("table")]
    let outer = block
    for (const table of tables) {
      const scroller = document.createElement("div")
      scroller.className = "wide"
      table.replaceWith(scroller)
      scroller.append(table)
      if (table === block) outer = scroller
    }
    return outer
  }

  /** The names GitHub gives headings, which links in documents count on. */
  function nameHeadings() {
    const used = new Map()
    for (const heading of article.querySelectorAll("h1, h2, h3, h4, h5, h6")) {
      const name = heading.textContent.trim().toLowerCase().replace(/[^\p{L}\p{M}\p{N}\p{Pc}\- ]/gu, "").replaceAll(" ", "-")
      const count = used.get(name) ?? 0
      used.set(name, count + 1)
      heading.id = count ? `${name}-${count}` : name
    }
  }

  globalThis.reader = {
    /** Show a document, or its new version: then only what changed is replaced,
        and what you were reading stays where it was. */
    show(text, address, isUpdate) {
      article = document.querySelector("article")
      base = address
      const fresh = blocks(text)
      const freshKeys = fresh.map((x) => x.outerHTML)
      const old = [...article.children]
      for (const block of article.querySelectorAll(":scope > .changed")) block.classList.remove("changed")
      let start = 0, end = 0
      if (isUpdate) {
        const most = Math.min(keys.length, freshKeys.length)
        while (start < most && keys[start] === freshKeys[start]) start++
        while (end < most - start && keys[keys.length - 1 - end] === freshKeys[freshKeys.length - 1 - end]) end++
      }
      const top = old.findIndex((x) => x.getBoundingClientRect().bottom > 0)
      const anchor = isUpdate && (top < start || top >= old.length - end) ? old[top] : null
      const before = anchor?.getBoundingClientRect().top

      const added = fresh.slice(start, fresh.length - end).map(dress)
      const next = old[old.length - end] ?? null
      for (const gone of old.slice(start, old.length - end)) gone.remove()
      for (const block of added) {
        if (isUpdate) block.classList.add("changed")
        article.insertBefore(block, next)
      }
      keys = freshKeys
      nameHeadings()
      if (anchor) scrollBy({ top: anchor.getBoundingClientRect().top - before, behavior: "instant" })
      else if (!isUpdate) scrollTo({ top: 0, behavior: "instant" })
    },
    /** Markdown from the web, as elements to put somewhere else. */
    remote(text, address) {
      base = address
      isRemote = true
      try { return blocks(text).map(dress) } finally { isRemote = false }
    },
    go(fragment) {
      const target = document.getElementById(fragment) ?? document.getElementById(fragment.toLowerCase())
      if (target) target.scrollIntoView()
      return !!target
    },
    position: () => scrollY,
    restore: (y) => scrollTo({ top: y, behavior: "instant" }),
    html: () => document.querySelector("article").innerHTML,
  }
})()
