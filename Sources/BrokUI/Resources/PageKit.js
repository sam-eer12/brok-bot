(() => {
  if (window.__brokPageAX) return;

  function isVisible(el) {
    const rect = el.getBoundingClientRect();
    const style = window.getComputedStyle(el);
    return (
      rect.width > 0 &&
      rect.height > 0 &&
      style.visibility !== "hidden" &&
      style.display !== "none"
    );
  }

  function labelFor(el) {
    return (
      el.getAttribute("aria-label") ||
      el.getAttribute("placeholder") ||
      el.getAttribute("title") ||
      (el.innerText || el.textContent || "").trim().slice(0, 120)
    );
  }

  window.__brokPageAX = {
    snapshot(limit = 120) {
      const selectors = "a, button, input, textarea, select, [role='button'], [role='link'], [contenteditable='true']";
      const nodes = Array.from(document.querySelectorAll(selectors));
      const items = [];
      let ref = 1;
      for (const el of nodes) {
        if (!isVisible(el)) continue;
        const type = (el.getAttribute("type") || "").toLowerCase();
        const isSecret = el.tagName === "INPUT" && type === "password";
        const refID = "b" + ref++;
        el.setAttribute("data-brok-ref", refID);
        items.push({
          ref: refID,
          tag: el.tagName.toLowerCase(),
          role: el.getAttribute("role") || el.tagName.toLowerCase(),
          label: labelFor(el),
          value: isSecret ? "[PASSWORD_FIELD]" : (el.value || "").slice(0, 120),
          href: el.getAttribute("href") || null
        });
        if (items.length >= limit) break;
      }
      return JSON.stringify({
        url: window.location.href,
        title: document.title,
        elements: items
      });
    },

    findTarget(selectorOrRef) {
      return (
        document.querySelector(`[data-brok-ref="${CSS.escape(selectorOrRef)}"]`) ||
        document.querySelector(selectorOrRef)
      );
    },

    click(selectorOrRef) {
      const el = this.findTarget(selectorOrRef);
      if (!el) return JSON.stringify({ ok: false, error: "Element not found" });
      el.focus();
      el.click();
      return JSON.stringify({ ok: true });
    },

    type(selectorOrRef, text, submit) {
      const el = this.findTarget(selectorOrRef);
      if (!el) return JSON.stringify({ ok: false, error: "Element not found" });
      el.focus();
      if ("value" in el) {
        el.value = text;
        el.dispatchEvent(new Event("input", { bubbles: true }));
        el.dispatchEvent(new Event("change", { bubbles: true }));
      } else {
        el.textContent = text;
      }
      if (submit && el.form) {
        el.form.requestSubmit ? el.form.requestSubmit() : el.form.submit();
      }
      return JSON.stringify({ ok: true });
    }
  };
})();
