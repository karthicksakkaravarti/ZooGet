const paths = {
  upload: "M12 16V3m-5 5 5-5 5 5M4 14v5a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-5",
  add: "M12 4v16M4 12h16",
  edit: "M4 16 16 4a2.83 2.83 0 0 1 4 4L8 20l-5 1 1-5Zm10-10 4 4",
  overview: "M3 3h7v9H3z M14 3h7v5h-7z M3 16h7v5H3z M14 12h7v9h-7z",
  pilotScorecard: "M4 20V4m0 16h17M9 16v-5m5 5V5m5 11V9",
  catalog: "M3 7l9-5 9 5v10l-9 5-9-5zM3 7l9 5 9-5M12 12v10M7.5 4.5l9 5",
  storefront: "M4 12v9h16v-9M2 8l2-5h16l2 5a3 3 0 0 1-5 2 3 3 0 0 1-5 0 3 3 0 0 1-5 0 3 3 0 0 1-5-2ZM9 21v-6h6v6",
  delivery: "M3 6l6-3 6 3 6-3v15l-6 3-6-3-6 3zM9 3v15M15 6v15",
  orders: "M6 4h12l2 17H4zM9 9a3 3 0 0 0 6 0",
  checkoutControls: "M3 6h3m4 0h11M3 18h11m4 0h3M6 6a2 2 0 1 0 4 0 2 2 0 1 0-4 0M14 18a2 2 0 1 0 4 0 2 2 0 1 0-4 0",
  orderSupport: "M4 13v-2a8 8 0 0 1 16 0v6a4 4 0 0 1-4 4h-4M4 11h3v6H4a2 2 0 0 1-2-2v-2a2 2 0 0 1 2-2ZM20 11h-3v6h3a2 2 0 0 0 2-2v-2a2 2 0 0 0-2-2Z",
  cancellations: "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0ZM6 6l12 12",
  itemRefunds: "M8 4L3 9l5 5M4 9h11a6 6 0 0 1 0 12h-4",
  paymentReview: "M3 5h18v10H3zM3 9h18M8 19l3 2 5-5",
  paymentReconciliation: "M4 8h16l-4-4M20 16H4l4 4",
  pilotPaymentExceptions: "M12 3L2 20h20zM12 9v4m0 3v.1",
  pilotSettlements: "M2 8l10-5 10 5zM5 11v6m7-6v6m7-6v6M3 21h18",
  stockDiscrepancies: "M4 5h10M4 10h7M4 15h5M19 14a4 4 0 1 1-8 0 4 4 0 1 1 8 0Zm-1 3 4 4",
  productRecalls: "M12 2l8 3v6c0 5-3 8-8 11-5-3-8-6-8-11V5zM12 7v5m0 3v.2",
  inventoryCycleCounts: "M8 5H5v16h14V5h-3M9 3h6v4H9zM8 13l3 3 5-5",
  privacyReview: "M8 10V7a4 4 0 1 1 8 0v3M5 10h14v11H5zM12 14v3",
  pin: "M19 10c0 5-7 12-7 12S5 15 5 10a7 7 0 1 1 14 0Zm-4.5 0a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0Z",
  menu: "M3 6h18M3 12h18M3 18h18", close: "M6 6l12 12M18 6L6 18",
  search: "M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0ZM15 15l6 6",
  arrow: "M9 6l6 6-6 6", arrowRight: "M4 12h16M14 6l6 6-6 6",
  clock: "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0ZM12 7v5l3 2",
  refresh: "M20 10a8 8 0 1 0-1 7M20 4v6h-6", check: "M5 12l5 5 9-10",
  panel: "M3 4h18v16H3zM9 4v16", globe: "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0ZM3 12h18M12 3q-8 9 0 18 8-9 0-18Z"
};

export function HubIcon({ name, size = 18 }: { name: keyof typeof paths; size?: number }) {
  return <svg viewBox="0 0 24 24" width={size} height={size} fill="none" stroke="currentColor"
    strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true" focusable="false">
    <path d={paths[name]} />
  </svg>;
}
