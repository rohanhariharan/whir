// What an agent sees and does on a page. It runs in a world of its own: the
// page can't see it, call it or change it, and shares only the document.
globalThis.whir ??= (() => {
  const elements = new Map()      // ref -> WeakRef(element)
  const names = new WeakMap()     // element -> ref
  let counter = 0

  const LINE_LIMIT = 1500
  const clip = (text, length) => text.length > length ? text.slice(0, length - 1) + "…" : text
  const tidy = text => (text ?? "").replace(/\s+/g, " ").trim()
  const quote = text => JSON.stringify(text)

  function refOf(element) {
    let ref = names.get(element)
    if (!ref) {
      ref = "e" + ++counter
      names.set(element, ref)
      elements.set(ref, new WeakRef(element))
    }
    return ref
  }

  const isVisible = element =>
    element.checkVisibility ? element.checkVisibility({ checkVisibilityCSS: true }) : element.getClientRects().length > 0

  const ROLES = {
    A: e => e.hasAttribute("href") ? "link" : null, BUTTON: () => "button", SUMMARY: () => "button",
    TEXTAREA: () => "textbox", SELECT: () => "combobox", IMG: () => "image", NAV: () => "navigation",
    MAIN: () => "main", HEADER: () => "header", FOOTER: () => "footer", FORM: () => "form", DIALOG: () => "dialog",
    ASIDE: () => "aside", IFRAME: () => "iframe", VIDEO: () => "video", AUDIO: () => "audio", TABLE: () => "table",
    INPUT: e => ({
      button: "button", submit: "button", reset: "button", image: "button", checkbox: "checkbox", radio: "radio",
      range: "slider", file: "file", hidden: null,
    })[e.type] ?? (e.type === "hidden" ? null : "textbox"),
  }
  const ACTIONABLE = new Set([
    "link", "button", "textbox", "combobox", "checkbox", "radio", "slider", "file", "menuitem", "tab", "option",
    "switch", "searchbox", "spinbutton", "treeitem", "menuitemcheckbox", "menuitemradio", "listbox",
  ])
  const GROUPS = new Set(["navigation", "main", "header", "footer", "form", "dialog", "alertdialog", "aside", "table", "menu", "tablist", "alert", "status"])

  const roleOf = element => element.getAttribute("role")?.split(" ")[0] || ROLES[element.tagName]?.(element) || null

  const isClickable = element => {
    if (element.isContentEditable && !element.parentElement?.isContentEditable) return true
    if (element.hasAttribute("onclick")) return true
    // A plain element styled as clickable. Only the outermost: the cursor is
    // inherited by everything inside it.
    const style = element.ownerDocument.defaultView.getComputedStyle(element)
    if (style.cursor !== "pointer") return false
    const parent = element.parentElement
    return !parent || element.ownerDocument.defaultView.getComputedStyle(parent).cursor !== "pointer"
  }

  // A label around a menu holds the menu's choices too, which aren't its name.
  function wordsOf(label) {
    if (!label.querySelector("select, textarea")) return label.innerText
    const copy = label.cloneNode(true)
    copy.querySelectorAll("select, textarea").forEach(field => field.remove())
    return copy.textContent
  }

  function nameOf(element, role) {
    const labelled = element.getAttribute("aria-labelledby")
    if (labelled) {
      const text = tidy(labelled.split(/\s+/).map(id => element.getRootNode().getElementById?.(id)?.textContent ?? "").join(" "))
      if (text) return text
    }
    const label = tidy(element.getAttribute("aria-label"))
    if (label) return label
    if (element.labels?.length) {
      const text = tidy([...element.labels].map(wordsOf).join(" "))
      if (text) return text
    }
    if (element.tagName === "INPUT" && ["button", "submit", "reset"].includes(element.type)) return element.value || element.type
    if (["textbox", "searchbox", "combobox", "spinbutton"].includes(role)) return tidy(element.placeholder || element.title || element.name)
    return tidy(element.alt) || tidy(element.innerText) || tidy(element.title)
      || tidy(element.querySelector?.("img[alt], svg title, [aria-label]")?.getAttribute?.("aria-label")
        ?? element.querySelector?.("img[alt]")?.alt ?? element.querySelector?.("svg title")?.textContent)
  }

  function detailsOf(element, role) {
    const out = []
    if (element.tagName === "INPUT" && ["textbox", "searchbox"].includes(role) && element.type !== "text") out.push(element.type)
    if (["textbox", "searchbox", "spinbutton", "slider"].includes(role) && "value" in element && element.value !== "") {
      out.push("value=" + (element.type === "password" ? "(hidden)" : quote(clip(element.value, 200))))
    }
    if (element.tagName === "SELECT") {
      out.push("value=" + quote(tidy(element.selectedOptions[0]?.label ?? "")))
      const options = [...element.options].map(o => tidy(o.label))
      out.push("options=" + quote(options.slice(0, 20)) + (options.length > 20 ? ` and ${options.length - 20} more` : ""))
    }
    if (element.checked || element.getAttribute("aria-checked") === "true") out.push("checked")
    if (element.disabled || element.getAttribute("aria-disabled") === "true") out.push("disabled")
    if (element.getAttribute("aria-selected") === "true") out.push("selected")
    const expanded = element.getAttribute("aria-expanded")
    if (expanded) out.push(expanded === "true" ? "expanded" : "collapsed")
    if (element === element.ownerDocument.activeElement && element !== element.ownerDocument.body) out.push("focused")
    if (role === "link") {
      const href = element.getAttribute("href")
      if (href && !href.startsWith("javascript:")) out.push("-> " + clip(href, 160))
    }
    return out.length ? " " + out.join(" ") : ""
  }

  /// The page as an outline: what there is to read, and a ref for everything
  /// there is to use.
  function snapshot(firstRef, interactiveOnly) {
    counter = Math.max(counter, firstRef)
    const lines = []
    let pending = "", truncated = false

    const add = (depth, text) => {
      if (lines.length >= LINE_LIMIT) { truncated = true; return }
      lines.push("  ".repeat(Math.min(depth, 12)) + text)
    }
    const flush = depth => {
      const text = tidy(pending)
      pending = ""
      if (text && !interactiveOnly) add(depth, clip(text, 1000))
    }

    const children = node => {
      if (node.shadowRoot) return [...node.shadowRoot.childNodes]
      if (node.tagName === "SLOT") {
        const assigned = node.assignedNodes()
        if (assigned.length) return assigned
      }
      return [...node.childNodes]
    }

    function walk(node, depth) {
      if (truncated) return
      if (node.nodeType === Node.TEXT_NODE) { pending += node.data; return }
      if (node.nodeType !== Node.ELEMENT_NODE) return
      if (["SCRIPT", "STYLE", "NOSCRIPT", "TEMPLATE", "HEAD"].includes(node.tagName)) return
      if (node.getAttribute("aria-hidden") === "true") return
      const style = node.ownerDocument.defaultView.getComputedStyle(node)
      if (style.display === "none") return
      const visible = style.display === "contents" || isVisible(node)
      if (!visible) {
        // Something hidden can still hold something that isn't.
        for (const child of node.children) walk(child, depth)
        return
      }
      if (node.tagName === "BR") { pending += " "; return }

      // A field is listed with its label as its name, so don't say it twice.
      if (node.tagName === "LABEL" && node.control) {
        flush(depth)
        for (const each of node.querySelectorAll("a[href], button, input, select, textarea")) walk(each, depth)
        return
      }

      const role = roleOf(node)
      const heading = /^H([1-6])$/.exec(node.tagName)
      if (heading) {
        flush(depth)
        const inner = node.querySelector("a[href], button")
        if (!interactiveOnly) add(depth, `heading ${quote(clip(tidy(node.innerText), 300))}`)
        if (inner) for (const each of node.querySelectorAll("a[href], button")) walk(each, depth + 1)
        return
      }
      if (ACTIONABLE.has(role) || isClickable(node)) {
        flush(depth)
        const shown = role ?? (node.isContentEditable ? "textbox" : "clickable")
        add(depth, `[${refOf(node)}] ${shown} ${quote(clip(nameOf(node, role), 200))}${detailsOf(node, role)}`)
        // Its text is its name. Look inside only for other things to use.
        if (!["link", "button", "option", "textbox", "combobox"].includes(shown)) {
          const inside = node.querySelectorAll("a[href], button, input, select, textarea, [role=button], [role=checkbox]")
          for (const each of inside) walk(each, depth + 1)
        }
        return
      }
      if (role === "image" || role === "img") {
        flush(depth)
        const name = nameOf(node, role)
        if (name && !interactiveOnly) add(depth, `image ${quote(clip(name, 200))}`)
        return
      }
      if (role === "iframe") {
        flush(depth)
        let inner = null
        try { inner = node.contentDocument?.body } catch {}
        add(depth, inner ? "iframe" : `iframe ${quote(clip(node.src, 160))} from another site, can't be read from here`)
        if (inner) { walk(inner, depth + 1); flush(depth + 1) }
        return
      }
      if (node.tagName === "TR" && !node.querySelector("a[href], button, input, select, textarea")) {
        flush(depth)
        if (!interactiveOnly) add(depth, clip([...node.cells].map(cell => tidy(cell.innerText)).join(" | "), 1000))
        return
      }

      const inline = style.display.startsWith("inline") || style.display === "contents"
      if (!inline) flush(depth)
      let inside = depth
      if (GROUPS.has(role)) {
        const name = tidy(node.getAttribute("aria-label"))
        add(depth, role + (name ? " " + quote(clip(name, 120)) : ""))
        inside = depth + 1
      }
      for (const child of children(node)) walk(child, inside)
      if (!inline) flush(inside)
    }

    if (document.body) walk(document.body, 0)
    flush(0)
    if (truncated) lines.push("… more below, cut off here. Read it with `text`, or use a narrower selector.")
    return { text: lines.join("\n"), lastRef: counter }
  }

  const describe = element => {
    const id = element.id ? "#" + element.id : ""
    const type = typeof element.className === "string" && element.className.trim() ? "." + element.className.trim().split(/\s+/)[0] : ""
    return element.tagName.toLowerCase() + id + type
  }

  /// A ref from `snapshot`, or a CSS selector.
  function find(target) {
    if (/^e\d+$/.test(target)) {
      const element = elements.get(target)?.deref()
      if (!element?.isConnected) throw new Error(`${target} is not on this page any more; take a new snapshot`)
      return element
    }
    let matches
    try { matches = [...document.querySelectorAll(target)] } catch { throw new Error(`${quote(target)} is not a ref or a CSS selector`) }
    const visible = matches.filter(isVisible)
    if (visible.length === 1) return visible[0]
    if (visible.length > 1) throw new Error(`${quote(target)} matches ${visible.length} elements; use a ref from a snapshot or a narrower selector`)
    throw new Error(matches.length ? `${quote(target)} is on the page but hidden` : `nothing matches ${quote(target)}`)
  }

  const centre = element => {
    const box = [...element.getClientRects()].find(r => r.width > 0 && r.height > 0) ?? element.getBoundingClientRect()
    return { x: box.left + box.width / 2, y: box.top + box.height / 2 }
  }

  function bring(target) {
    const element = find(target)
    element.scrollIntoView({ block: "center", inline: "nearest", behavior: "instant" })
    return element
  }

  function pointer(element, at, types) {
    const view = element.ownerDocument.defaultView
    let allowed = true
    for (const type of types) {
      const Kind = type.startsWith("pointer") ? view.PointerEvent : view.MouseEvent
      const down = type.endsWith("down")
      const event = new Kind(type, {
        bubbles: true, cancelable: true, composed: true, view, clientX: at.x, clientY: at.y, button: 0,
        buttons: down ? 1 : 0, detail: type.startsWith("pointer") ? 0 : 1, pointerId: 1, pointerType: "mouse", isPrimary: true,
      })
      const passed = element.dispatchEvent(event)
      if (type === "mousedown") allowed = passed
    }
    return allowed
  }

  function click(target) {
    const element = bring(target)
    if (element.disabled || element.getAttribute("aria-disabled") === "true") throw new Error(`${target} is disabled`)
    if (element.tagName === "SELECT" || element.tagName === "OPTION") throw new Error("use `select` to choose from a list")
    if (element.tagName === "INPUT" && element.type === "file") throw new Error("only a person can choose a file to upload")
    const at = centre(element)
    const hit = element.getRootNode().elementFromPoint?.(at.x, at.y)
    const label = hit?.closest?.("label")
    const related = !hit || element.contains(hit) || hit.contains(element) || (label && label.control === element)
    // A person couldn't click through it either.
    if (!related) throw new Error(`${target} is covered by ${describe(hit)}`)
    const actual = hit && element.contains(hit) ? hit : element
    pointer(actual, at, ["pointerover", "mouseover", "pointermove", "mousemove"])
    if (pointer(actual, at, ["pointerdown", "mousedown"])) {
      const focusable = actual.closest("a[href], button, input, textarea, select, [tabindex], [contenteditable]")
      if (focusable) focusable.focus({ preventScroll: true })
      else element.ownerDocument.activeElement?.blur?.()
    }
    pointer(actual, at, ["pointerup", "mouseup", "click"])
  }

  function hover(target) {
    const element = bring(target)
    pointer(element, centre(element), ["pointerover", "pointerenter", "mouseover", "mouseenter", "pointermove", "mousemove"])
  }

  const changed = (element, data) => {
    element.dispatchEvent(new InputEvent("input", { bubbles: true, composed: true, inputType: "insertText", data }))
    element.dispatchEvent(new Event("change", { bubbles: true }))
  }

  function fill(target, text) {
    const element = bring(target)
    if (element.disabled || element.readOnly) throw new Error(`${target} can't be edited`)
    element.focus({ preventScroll: true })
    if (element.isContentEditable) {
      element.ownerDocument.getSelection().selectAllChildren(element)
      element.ownerDocument.execCommand(text ? "insertText" : "delete", false, text)
      return
    }
    const isInput = element.tagName === "INPUT"
    if (isInput && ["checkbox", "radio", "button", "submit", "reset", "image"].includes(element.type)) throw new Error(`use \`click\` on ${target}`)
    if (isInput && element.type === "file") throw new Error("only a person can choose a file to upload")
    if (element.tagName === "SELECT") throw new Error("use `select` to choose from a list")
    if (!isInput && element.tagName !== "TEXTAREA") throw new Error(`${target} is a ${describe(element)}, not something to type in`)
    element.value = text
    const kept = element.value.replace(/\r\n/g, "\n")
    if (text && kept !== text.replace(/\r\n/g, "\n") && (kept === "" || ["date", "time", "number", "color", "month", "week", "datetime-local"].includes(element.type))) {
      throw new Error(`the page didn't accept that value for a ${element.type} field`)
    }
    changed(element, text)
  }

  function type(text) {
    const element = document.activeElement
    if (!element || element === document.body) throw new Error("nothing on the page has the cursor; click a field first")
    if (!document.execCommand("insertText", false, text)) throw new Error("the page didn't accept the text")
  }

  function select(target, choice) {
    const element = bring(target)
    if (element.tagName !== "SELECT") throw new Error(`${target} is not a list of choices; click it instead`)
    const option = [...element.options].find(o => o.value === choice) ?? [...element.options].find(o => tidy(o.label) === tidy(choice))
    if (!option) throw new Error(`no choice called ${quote(choice)}`)
    if (element.multiple) option.selected = true
    else element.value = option.value
    element.dispatchEvent(new Event("input", { bubbles: true, composed: true }))
    element.dispatchEvent(new Event("change", { bubbles: true }))
  }

  function scroll(where) {
    const page = Math.max(100, innerHeight * 0.85)
    const moves = { up: [0, -page], down: [0, page], top: [0, -1e9], bottom: [0, 1e9] }
    if (moves[where]) scrollBy({ left: 0, top: moves[where][1], behavior: "instant" })
    else bring(where)
    const end = document.documentElement.scrollHeight - innerHeight
    return end <= 0 ? "the whole page fits" : `at ${Math.round(scrollY / end * 100)}% of the page`
  }

  const has = target => { try { return isVisible(find(target)) } catch (e) { return /matches \d+/.test(e.message) } }
  const text = target => target ? find(target).innerText : document.body?.innerText ?? ""

  return { snapshot, click, hover, fill, type, select, scroll, has, text }
})()
