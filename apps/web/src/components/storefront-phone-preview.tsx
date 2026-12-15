import Image from "next/image";
import { useState } from "react";
import { formatPrice, isProductImageUrl, type Language } from "@zooget/core";
import carrot from "../../../mobile/assets/catalog/carrot.jpg";
import rice from "../../../mobile/assets/catalog/ponni-rice.jpg";
import soap from "../../../mobile/assets/catalog/dishwashing-bar.jpg";
import tomato from "../../../mobile/assets/catalog/tomato.jpg";
import produce from "../../../mobile/assets/catalog/produce.jpg";
import pantry from "../../../mobile/assets/catalog/pantry.jpg";
import household from "../../../mobile/assets/catalog/household.jpg";
import fringe from "../../../mobile/assets/winter-preview/fringe.png";
import sale from "../../../mobile/assets/winter-preview/winter-sale.png";
import wave from "../../../mobile/assets/winter-preview/wave.png";
import market from "../../../mobile/assets/winter-preview/market.png";
import { adminCopy } from "./admin-copy";
import type { AdminProduct, AdminCategory } from "./admin-model";
import { storefrontEditorCopy } from "./storefront-editor-copy";
import { previewProducts, type HomeLayout } from "./storefront-editor-model";

const fallback = { pantry, household, produce };
const samplePhotos = new Map([
  ["tomato", tomato], ["tomatoes", tomato], ["staging-carrot-500g", carrot],
  ["ponni-rice", rice], ["staging-ponni-rice-1kg", rice],
  ["dishwashing-bar", soap], ["staging-dishwashing-bar-200g", soap]
]);

export function ProductImage({ product }: { product: AdminProduct }) {
  const [failed, setFailed] = useState<string>();
  const url = product.image_url;
  const photo = samplePhotos.get(product.slug) ?? fallback[product.category];
  // Never proxy a staff-supplied URL through the Next.js image service.
  return url && url !== failed && isProductImageUrl(url) ?
    <img className="home-img" src={url} alt="" referrerPolicy="no-referrer" loading="lazy" onError={() => setFailed(url)} /> :
    <Image className="home-img" src={photo} alt="" width={88} height={88} />;
}

// Same transparent grocery atlas and crops as the app's winter/art.tsx.
const bounds = { produce: [423, 69, 402, 339], pantry: [832, 21, 373, 396], household: [53, 445, 324, 389] };
function Artwork({ category }: { category: AdminCategory }) {
  const [x, y, w, h] = bounds[category];
  return <span className="home-art" style={{ aspectRatio: w / h }}>
    <Image src={market} alt="" width={640} height={640} style={{
      width: 125400 / w + "%", left: -100 * x / w + "%", top: -100 * y / h + "%"
    }} />
  </span>;
}

export function PhonePreview({ language, catalog, layout }: {
  language: Language; catalog: AdminProduct[]; layout: HomeLayout;
}) {
  const [override, setOverride] = useState<Language>();
  const locale = override ?? language;
  const t = storefrontEditorCopy[language];
  const app = storefrontEditorCopy[locale];
  const categories = adminCopy[locale].categories;
  const { products, featured, groups, hero } = previewProducts(catalog, layout.featuredIds);
  const title = (locale === "en" ? layout.bannerEn : layout.bannerTa).trim();
  const winter = layout.theme === "winter";
  const name = (product: AdminProduct) => locale === "ta" ? product.name_ta : product.name_en;

  return <aside className="home-preview" aria-labelledby="home-preview-title">
    <div className="home-pair">
      <h3 id="home-preview-title">{t.preview}</h3>
      <div className="home-languages" role="group" aria-label={t.previewLanguage}>
        {(["en", "ta"] as const).map(lang => <button type="button" className="quiet" key={lang} lang={lang}
          aria-pressed={locale === lang} onClick={() => setOverride(lang)}>{lang === "en" ? "English" : "தமிழ்"}</button>)}
      </div>
    </div>
    <div className="home-phone" data-theme={layout.theme} lang={locale} tabIndex={0} role="region" aria-label={app.preview}>
      <div className="home-phone-top">
        <div className="home-phone-brand"><Image src="/brand/zooget-mark.png" width={17} height={22} alt="" />
          ZooGet <small>{locale === "en" ? "Ramanathapuram" : "ராமநாதபுரம்"}</small>
        </div>
        <div className="home-phone-search">
          <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.5" aria-hidden="true">
            <circle cx="10" cy="10" r="7" /><path d="m15 15 7 7" />
          </svg>
          {app.search}
        </div>
        <div className="home-rail"><span>{app.all}</span>{groups.map(key => <span key={key}>{categories[key]}</span>)}</div>
      </div>
      {layout.sections.map(section => {
        if (section === "campaign") return hero && <div key={section}>
          <div className="home-campaign">
            <div className="home-headline">
              {winter && <Image className="home-wave" src={wave} alt="" width={400} height={88} />}
              {winter && locale === "en" && title === "Winter sale"
                ? <Image className="home-sale" src={sale} width={250} height={83} alt={title} />
                : <strong>{title}</strong>}
            </div>
            <div className="home-deals">
              <div className="home-lead">
                <strong>{name(hero)}</strong><small>{hero.pack_size}</small>
                <b>{formatPrice(hero.price_paise, locale)}</b><ProductImage product={hero} />
              </div>
              <div className="home-groups">
                {groups.map((key, i) => {
                  const count = products.filter(product => product.category === key).length;
                  const amount = locale === "ta" ? (count === 1 ? "பொருள்" : "பொருட்கள்") : (count === 1 ? "item" : "items");
                  return <div key={key} className={groups.length < 3 || i === 2 ? "home-wide" : ""}>
                    <div><small>{count} {amount}</small>{categories[key]}</div><Artwork category={key} />
                  </div>;
                })}
              </div>
            </div>
          </div>
          {winter && <Image className="home-fringe" src={fringe} width={400} height={38} alt="" />}
        </div>;
        if (section === "collections") return groups.length > 0 && <div className="home-block" key={section}>
          <strong>{app.sections.collections}</strong>
          <div className="home-collections">{groups.map(key =>
            <div key={key}><Artwork category={key} />{categories[key]}</div>)}
          </div>
        </div>;
        if (section === "featured" && !featured.length) return null;
        return <div className="home-block" key={section}>
          <strong>{app.sections[section]}</strong>
          <div className={section === "featured" ? "home-featured" : "home-grid"}>
            {(section === "featured" ? featured : products).map(row =>
              <div key={row.id}>
                <ProductImage product={row} />
                <div><b>{name(row)}</b><small>{row.pack_size}</small><b>{formatPrice(row.price_paise, locale)}</b></div>
              </div>)}
          </div>
          {!products.length && <p>{app.empty}</p>}
        </div>;
      })}
    </div>
    <p className="admin-help">{t.previewNote}</p>
  </aside>;
}
