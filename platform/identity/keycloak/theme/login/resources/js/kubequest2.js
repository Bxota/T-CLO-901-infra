// KubeQuest login theme: light/dark toggle, busy submit buttons, live password rules.
const root = document.documentElement;
const storedTheme = () => { try { return localStorage.getItem("kq-theme"); } catch { return null; } };

// ---------- Light/dark toggle (initial value is set inline in <head> to avoid a flash) ----------
const toggle = document.querySelector("[data-kq-theme-toggle]");
const syncToggle = () => {
    const label = root.dataset.theme === "dark" ? toggle.dataset.labelLight : toggle.dataset.labelDark;
    toggle.setAttribute("aria-label", label);
    toggle.title = label;
};
if (toggle) {
    syncToggle();
    toggle.addEventListener("click", () => {
        root.dataset.theme = root.dataset.theme === "dark" ? "light" : "dark";
        try { localStorage.setItem("kq-theme", root.dataset.theme); } catch {}
        syncToggle();
    });
    // No explicit choice yet: keep following the OS.
    matchMedia("(prefers-color-scheme: dark)").addEventListener("change", (event) => {
        if (storedTheme()) return;
        root.dataset.theme = event.matches ? "dark" : "light";
        syncToggle();
    });
}

// ---------- Busy state on submit + no double submit ----------
document.addEventListener("submit", (event) => {
    if (event.defaultPrevented) return;
    const form = event.target;
    if (form.dataset.kqBusy) { event.preventDefault(); return; }
    form.dataset.kqBusy = "1";
    const button = event.submitter;
    if (!button) return;
    // Next task: the browser has already built the form data, so the button's own name/value is sent unchanged.
    setTimeout(() => {
        button.dataset.kqLabel = button.value;
        button.classList.add("kq-busy");
        button.setAttribute("aria-busy", "true");
        if (button.tagName === "INPUT") button.value += "…";
    });
});
// Back/forward cache restores the page as it was left: undo the busy state.
addEventListener("pageshow", (event) => {
    if (!event.persisted) return;
    document.querySelectorAll("form[data-kq-busy]").forEach((form) => delete form.dataset.kqBusy);
    document.querySelectorAll(".kq-busy").forEach((button) => {
        button.classList.remove("kq-busy");
        button.removeAttribute("aria-busy");
        button.disabled = false;
        if (button.tagName === "INPUT") button.value = button.dataset.kqLabel;
    });
});

// ---------- Password rules checklist (register, update password) ----------
// Same counting as Keycloak's policy providers (Java String length, Character.isUpperCase/isDigit/isLetterOrDigit).
const counters = {
    length: (v) => v.length,
    upperCase: (v) => (v.match(/\p{Lu}/gu) || []).length,
    lowerCase: (v) => (v.match(/\p{Ll}/gu) || []).length,
    digits: (v) => (v.match(/\p{Nd}/gu) || []).length,
    specialChars: (v) => (v.match(/[^\p{L}\p{Nd}]/gu) || []).length,
};
const rulesTemplate = document.getElementById("kq-password-rules");
const newPassword = document.querySelector('input[type="password"][autocomplete="new-password"]');
if (rulesTemplate && newPassword && rulesTemplate.content.querySelector("li")) {
    const rules = rulesTemplate.content.firstElementChild.cloneNode(true);
    (newPassword.closest(".kq-input-group") ?? newPassword).after(rules);
    newPassword.setAttribute("aria-describedby", `${newPassword.getAttribute("aria-describedby") ?? ""} kq-rules`.trim());
    const items = [...rules.querySelectorAll("li")];
    items.forEach((li) => li.insertAdjacentHTML("beforeend", '<span class="kq-sr"></span>'));
    const update = () => items.forEach((li) => {
        const met = counters[li.dataset.rule](newPassword.value) >= Number(li.dataset.min);
        li.classList.toggle("is-met", met);
        li.lastElementChild.textContent = ` (${met ? rules.dataset.met : rules.dataset.unmet})`;
    });
    newPassword.addEventListener("input", update);
    update();
}
