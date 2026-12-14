select jsonb_build_object(
  'counts', jsonb_build_object(
    'reservations', (select count(*) from zooget_private.checkout_reservations),
    'addresses', (select count(*) from zooget_private.checkout_delivery_addresses),
    'reservationItems', (select count(*) from zooget_private.checkout_reservation_items),
    'openReservations', (select count(*) from zooget_private.checkout_reservations where released_at is null),
    'payments', (select count(*) from zooget_private.checkout_payments),
    'captures', (select count(*) from zooget_private.checkout_captures),
    'orders', (select count(*) from zooget_private.checkout_orders),
    'refundReviews', (select count(*) from zooget_private.checkout_captures where disposition = 'refund_required')
  ),
  'stock', (select jsonb_object_agg(product_id, available_units) from zooget_private.hub_catalog),
  'reservations', (
    select jsonb_object_agg(r.request_id, jsonb_build_object(
      'reservationId', r.id,
      'customer', r.user_id,
      'amountPaise', r.subtotal_paise,
      'address', a.address_line,
      'landmark', a.landmark,
      'coordinates', jsonb_build_array(r.latitude, r.longitude),
      'closed', r.released_at is not null,
      'items', (select jsonb_object_agg(i.product_id, i.quantity)
        from zooget_private.checkout_reservation_items i where i.reservation_id = r.id),
      'itemSnapshots', (select jsonb_object_agg(i->>'product_id', jsonb_build_array(i->'quantity', i->'unit_price_paise'))
        from jsonb_array_elements(r.items) i),
      'providerOrder', p.provider_order_id,
      'paymentAmount', p.amount_paise,
      'paymentCurrency', p.currency,
      'testPayment', p.razorpay_test,
      'providerPayment', c.provider_payment_id,
      'captureAmount', c.amount_paise,
      'captureCurrency', c.currency,
      'captureDisposition', c.disposition,
      'orderId', o.id,
      'orderAmount', o.subtotal_paise,
      'orderItemsMatch', o.items = r.items
    ))
    from zooget_private.checkout_reservations r
    left join zooget_private.checkout_delivery_addresses a on a.reservation_id = r.id
    left join zooget_private.checkout_payments p on p.reservation_id = r.id
    left join zooget_private.checkout_captures c on c.reservation_id = r.id
    left join zooget_private.checkout_orders o on o.reservation_id = r.id
  )
);
