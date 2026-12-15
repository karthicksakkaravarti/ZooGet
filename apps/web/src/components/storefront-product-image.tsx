import Image from "next/image";
import { useState } from "react";
import { isProductImageUrl } from "@zooget/core";
import carrot from "../../../mobile/assets/catalog/carrot.jpg";
import rice from "../../../mobile/assets/catalog/ponni-rice.jpg";
import soap from "../../../mobile/assets/catalog/dishwashing-bar.jpg";
import tomato from "../../../mobile/assets/catalog/tomato.jpg";
import produce from "../../../mobile/assets/catalog/produce.jpg";
import pantry from "../../../mobile/assets/catalog/pantry.jpg";
import household from "../../../mobile/assets/catalog/household.jpg";
import type { AdminProduct } from "./admin-model";

const fallback = { pantry, household, produce };
const samplePhotos = new Map([
  ["tomato", tomato], ["tomatoes", tomato], ["staging-carrot-500g", carrot],
  ["ponni-rice", rice], ["staging-ponni-rice-1kg", rice],
  ["dishwashing-bar", soap], ["staging-dishwashing-bar-200g", soap]
]);

export function ProductImage({ product }: { product: Pick<AdminProduct, "slug" | "category" | "image_url"> }) {
  const [failed, setFailed] = useState<string>();
  const url = product.image_url;
  const photo = samplePhotos.get(product.slug) ?? fallback[product.category];
  // Never proxy a staff-supplied URL through the Next.js image service.
  return url && url !== failed && isProductImageUrl(url) ?
    <img className="home-img" src={url} alt="" referrerPolicy="no-referrer" loading="lazy" onError={() => setFailed(url)} /> :
    <Image className="home-img" src={photo} alt="" width={88} height={88} />;
}
