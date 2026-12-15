import type { Language } from "@zooget/core";
import { useEffect, useRef, useState, type ReactNode } from "react";
import { HubIcon } from "./hub-icon";
import { Brand } from "./brand";

const groups = [
  { en: "Workspace", ta: "பணியிடம்", items: ["overview", "pilotScorecard"] },
  { en: "Store", ta: "கடை", items: ["catalog", "storefront", "delivery", "checkoutControls"] },
  { en: "Orders", ta: "ஆர்டர்கள்", items: ["orders", "orderSupport", "cancellations", "itemRefunds"] },
  { en: "Inventory", ta: "இருப்பு", items: ["inventoryCycleCounts", "stockDiscrepancies", "productRecalls"] },
  { en: "Payments", ta: "கட்டணங்கள்", items: ["paymentReview", "paymentReconciliation", "pilotPaymentExceptions", "pilotSettlements"] },
  { en: "Privacy", ta: "தனியுரிமை", items: ["privacyReview"] }
] as const;

export type HubSection = (typeof groups)[number]["items"][number];
export type HubSections = Record<HubSection, string | false | null>;
const mobile = "(max-width: 900px)";

export function HubNavigation({ sections, current, language, title, navigate, children }: {
  sections: HubSections; current: HubSection; language: Language; title: string;
  navigate: (key: HubSection) => boolean; children: ReactNode;
}) {
  const [collapsed, setCollapsed] = useState(false);
  const [filter, setFilter] = useState("");
  const drawer = useRef<HTMLDialogElement>(null);
  const sidebar = useRef<HTMLElement>(null);
  const english = language === "en";
  const query = filter.trim().toLocaleLowerCase();
  const visible = groups.map(group => ({
    ...group, items: group.items.filter(key => {
      const label = sections[key];
      return label && (label + " " + group[language]).toLocaleLowerCase().includes(query);
    })
  })).filter(group => group.items.length);

  useEffect(() => {
    const media = window.matchMedia(mobile);
    const resize = () => {
      if (!media.matches) drawer.current?.close();
      setFilter("");
    };
    function shortcut(event: KeyboardEvent) {
      if (event.key.toLowerCase() !== "k" || !(event.metaKey || event.ctrlKey) ||
        document.querySelector("dialog[open]")) return;
      event.preventDefault();
      if (media.matches) drawer.current?.showModal();
      else setCollapsed(false);
      requestAnimationFrame(() => {
        const menu = media.matches ? drawer.current : sidebar.current;
        menu?.querySelector("input")?.focus();
      });
    }
    media.addEventListener("change", resize);
    window.addEventListener("keydown", shortcut);
    return () => {
      media.removeEventListener("change", resize);
      window.removeEventListener("keydown", shortcut);
    };
  }, []);

  function open(key: HubSection) {
    if (!navigate(key)) return;
    drawer.current?.close();
    setFilter("");
  }

  function menu(compact: boolean) {
    const prompt = english ? "Find a section" : "பகுதியைத் தேடு";
    return <nav aria-label={title} className="hub-menu">
      {!compact && <label className="hub-filter">
        <HubIcon name="search" size={17} />
        <input type="search" value={filter} onChange={e => setFilter(e.target.value)} aria-label={prompt}
          placeholder={prompt} onKeyDown={e => {
            if (e.key === "Escape" && filter) { e.preventDefault(); setFilter(""); }
            if (e.key === "Enter" && visible.length) open(visible[0].items[0]);
          }} />
        {!filter && <kbd>⌘ K</kbd>}
      </label>}
      {!visible.length && <p role="status">{english ? "No matching sections" : "பகுதிகள் எதுவும் இல்லை"}</p>}
      {visible.map(group => <div key={group.en} className="hub-group">
        {!compact && <h2>{group[language]}</h2>}
        {group.items.map(key => {
          const label = sections[key];
          if (!label) return null;
          return <button type="button" key={key} aria-current={current === key ? "page" : undefined}
            aria-label={label} title={compact ? label : undefined} onClick={() => open(key)}>
            <HubIcon name={key} size={19} />
            {!compact && <span>{label}</span>}
          </button>;
        })}
      </div>)}
    </nav>;
  }

  const collapseLabel = collapsed ? (english ? "Expand sidebar" : "பட்டியை விரி") :
    (english ? "Collapse sidebar" : "பட்டியைச் சுருக்கு");
  return <div className="hub-layout" data-compact={collapsed}>
    <aside className="hub-sidebar" ref={sidebar}>
      {menu(collapsed)}
      <button type="button" className="hub-collapse" aria-expanded={!collapsed} aria-label={collapseLabel}
        title={collapseLabel} onClick={() => { setCollapsed(!collapsed); setFilter(""); }}>
        <HubIcon name="panel" />{!collapsed && collapseLabel}
      </button>
    </aside>
    <button type="button" className="hub-mobile-nav" aria-haspopup="dialog" onClick={() => drawer.current?.showModal()}>
      <HubIcon name="menu" size={20}/><span>{sections[current]}</span><HubIcon name="arrow" />
    </button>
    <dialog className="hub-drawer" ref={drawer} aria-label={title} onClose={() => setFilter("")}
      onClick={event => {
        if (event.target === event.currentTarget && event.clientX > event.currentTarget.getBoundingClientRect().right) {
          event.currentTarget.close();
        }
      }}>
      <div className="hub-drawer-head"><Brand />
        <button type="button" onClick={() => drawer.current?.close()} aria-label={english ? "Close" : "மூடு"}>
          <HubIcon name="close" size={22}/>
        </button>
      </div>
      {menu(false)}
    </dialog>
    <div className="hub-workspace" id="hub-panel" tabIndex={-1} role="region" aria-label={sections[current] || title}>
      {children}
    </div>
  </div>;
}
