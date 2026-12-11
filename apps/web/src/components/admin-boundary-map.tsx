"use client";

import { useState, type MouseEvent } from "react";
import type { AdminLabels } from "./admin-copy";
import type { Coordinates } from "./admin-model";

const cityCenter: Coordinates = [78.83, 9.37];
const width = 768;
const height = 360;
const tileSize = 256;
const initialZoom = 15;
const minZoom = 13;
const maxZoom = 18;
const tileUrl = process.env.NEXT_PUBLIC_ZOOGET_MAP_TILE_URL || "https://tile.openstreetmap.org/{z}/{x}/{y}.png";

function project([longitude, latitude]: Coordinates, zoom: number): Coordinates {
  const size = tileSize * 2 ** zoom;
  const radians = Math.max(-85, Math.min(85, latitude)) * Math.PI / 180;
  return [
    (longitude + 180) / 360 * size,
    (1 - Math.asinh(Math.tan(radians)) / Math.PI) / 2 * size
  ];
}

function unproject([x, y]: Coordinates, zoom: number): Coordinates {
  const size = tileSize * 2 ** zoom;
  return [
    x / size * 360 - 180,
    Math.atan(Math.sinh(Math.PI * (1 - 2 * y / size))) * 180 / Math.PI
  ];
}

export function AdminBoundaryMap({ points, labels, canAdd, onAdd }: {
  points: (Coordinates | null)[];
  labels: AdminLabels;
  canAdd: boolean;
  onAdd: (point: Coordinates) => void;
}) {
  const [center, setCenter] = useState<Coordinates>(() => points.find((point) => point !== null) ?? cityCenter);
  const [zoom, setZoom] = useState(initialZoom);
  const [centerX, centerY] = project(center, zoom);
  const left = centerX - width / 2;
  const top = centerY - height / 2;
  const tiles = [];

  for (let x = Math.floor(left / tileSize); x <= Math.floor((left + width) / tileSize); x++) {
    for (let y = Math.floor(top / tileSize); y <= Math.floor((top + height) / tileSize); y++) {
      if (x < 0 || y < 0 || x >= 2 ** zoom || y >= 2 ** zoom) continue;
      tiles.push(<image key={`${zoom}/${x}/${y}`}
        href={tileUrl.replace("{z}", String(zoom)).replace("{x}", String(x)).replace("{y}", String(y))}
        onError={(event) => { event.currentTarget.style.visibility = "hidden"; }}
        x={x * tileSize - left} y={y * tileSize - top} width={tileSize} height={tileSize} />);
    }
  }

  const outline = points.flatMap((point, index) => {
    if (!point) return [];
    const [x, y] = project(point, zoom);
    return [{ x: x - left, y: y - top, index }];
  });
  const outlineCoordinates = outline.map(({ x, y }) => `${x},${y}`).join(" ");

  function placePoint(event: MouseEvent<SVGSVGElement>) {
    if (!canAdd) return;
    const bounds = event.currentTarget.getBoundingClientRect();
    const [longitude, latitude] = unproject([
      left + (event.clientX - bounds.left) / bounds.width * width,
      top + (event.clientY - bounds.top) / bounds.height * height
    ], zoom);
    onAdd([Number(longitude.toFixed(6)), Number(latitude.toFixed(6))]);
  }

  function pan(x: number, y: number) {
    const [longitude, latitude] = unproject([centerX + x, centerY + y], zoom);
    setCenter([Math.max(-179, Math.min(179, longitude)), Math.max(-84, Math.min(84, latitude))]);
  }

  return <div className="admin-map">
    <div className="admin-map-controls">
      <div className="admin-button-group">
        <button type="button" className="quiet" aria-label={labels.zoomOut} disabled={zoom <= minZoom}
          onClick={() => setZoom(zoom - 1)}>−</button>
        <button type="button" className="quiet" aria-label={labels.zoomIn} disabled={zoom >= maxZoom}
          onClick={() => setZoom(zoom + 1)}>+</button>
      </div>
      <div className="admin-button-group">
        <button type="button" className="quiet" aria-label={labels.north} onClick={() => pan(0, -height / 3)}>↑</button>
        <button type="button" className="quiet" aria-label={labels.west} onClick={() => pan(-width / 3, 0)}>←</button>
        <button type="button" className="quiet" aria-label={labels.east} onClick={() => pan(width / 3, 0)}>→</button>
        <button type="button" className="quiet" aria-label={labels.south} onClick={() => pan(0, height / 3)}>↓</button>
      </div>
      <button className="quiet" type="button" onClick={() => { setCenter(cityCenter); setZoom(initialZoom); }}>{labels.resetMap}</button>
    </div>
    <svg className={canAdd ? "admin-map-can-add" : undefined} role="img" aria-label={labels.mapLabel}
      viewBox={`0 0 ${width} ${height}`} onClick={placePoint}>
      {tiles}
      {outline.length === points.length && outline.length >= 3 ?
        <polygon points={outlineCoordinates} fill="#F5A000" fillOpacity=".28" stroke="#0B2245" strokeWidth="3" /> :
        <polyline points={outlineCoordinates} fill="none" stroke="#0B2245" strokeWidth="3" />}
      {outline.map(({ x, y, index }) => <g key={index}>
        <circle cx={x} cy={y} r="12" fill="#0B2245" stroke="#FFF8EC" strokeWidth="2" />
        <text x={x} y={y} dy=".34em" textAnchor="middle" fontSize="13" fontWeight="700" fill="#FFFFFF">{index + 1}</text>
      </g>)}
    </svg>
    <div className="admin-map-attribution"><a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noreferrer">
      © OpenStreetMap contributors
    </a></div>
  </div>;
}
