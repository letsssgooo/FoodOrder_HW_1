-- База заказов.
CREATE TABLE orders (
    order_id uuid PRIMARY KEY,
    customer_id uuid NOT NULL,
    merchant_id uuid NOT NULL,
    zone_id uuid NOT NULL,
    country char(2) NOT NULL,
    currency char(3) NOT NULL,
    payment_method text NOT NULL CHECK (payment_method IN ('online', 'cash')),
    status text NOT NULL CHECK (status IN ('awaiting_payment','awaiting_acceptance','payment_declined','accepted','ready','courier_assigned','picked_up','delivered','rejected','cancelled')),
    payment_status text NOT NULL DEFAULT 'pending' CHECK (payment_status IN ('pending','paid','declined','refund_pending','refunded','refund_failed')),
    goods_subtotal bigint NOT NULL CHECK (goods_subtotal >= 0),
    delivery_fee bigint NOT NULL CHECK (delivery_fee >= 0),
    total bigint GENERATED ALWAYS AS (goods_subtotal + delivery_fee) STORED,
    items_snapshot jsonb NOT NULL,
    pickup_address text NOT NULL,
    delivery_address text NOT NULL,
    delivery_point point NOT NULL,
    delivery_id uuid,
    payment_id uuid,
    payment_url text,
    refund_amount bigint CHECK (refund_amount >= 0),
    cancellation_state text CHECK (cancellation_state IN ('requested', 'approved', 'rejected')),
    version bigint NOT NULL DEFAULT 1,
    payment_version bigint NOT NULL DEFAULT 0,
    delivery_version bigint NOT NULL DEFAULT 0,
    created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX orders_by_merchant_queue ON orders (merchant_id, created_at DESC, order_id DESC)
    WHERE status NOT IN ('awaiting_payment', 'payment_declined');

-- Записать заказ и команду к публикации (insert_order_and_outbox).
INSERT INTO orders (order_id, customer_id, merchant_id, zone_id, country, currency, payment_method, status,
    goods_subtotal, delivery_fee, items_snapshot, pickup_address, delivery_address, delivery_point)
VALUES ($1,$2,$3,$4,$5,$6,$7,CASE WHEN $7='online' THEN 'awaiting_payment' ELSE 'awaiting_acceptance' END,
    $8,$9,$10,$11,$12,$13) RETURNING *;

-- Прочитать заказ клиента (select_order_for_client).
SELECT * FROM orders WHERE order_id = $1 AND customer_id = $2;

-- Прочитать очередь заказов заведения (select_merchant_queue).
SELECT * FROM orders WHERE merchant_id = $1 AND status NOT IN ('awaiting_payment', 'payment_declined')
  AND ($2::text IS NULL OR status = $2) AND ($3::timestamptz IS NULL OR (created_at, order_id) < ($3, $4))
  AND (payment_method = 'cash' OR payment_status IN ('paid','refund_pending','refunded','refund_failed'))
ORDER BY created_at DESC, order_id DESC LIMIT $5::integer;

-- Прочитать заказ заведения (select_merchant_order).
SELECT * FROM orders WHERE order_id = $1 AND merchant_id = $2
  AND status NOT IN ('awaiting_payment', 'payment_declined') AND (payment_method = 'cash' OR payment_status IN ('paid','refund_pending','refunded','refund_failed'));

-- Заблокировать заказ для принятия решения (lock_order).
SELECT * FROM orders WHERE order_id = $1 FOR UPDATE;

-- Отменить заказ или зарегистрировать запрос (cancel_order_or_register_request).
UPDATE orders SET status = CASE WHEN status IN ('awaiting_payment','awaiting_acceptance') THEN 'cancelled' ELSE status END,
    cancellation_state = CASE WHEN status IN ('awaiting_payment','awaiting_acceptance') THEN 'approved' ELSE 'requested' END,
    refund_amount = CASE WHEN status IN ('awaiting_payment','awaiting_acceptance') AND payment_status = 'paid'
        AND payment_method = 'online' THEN total ELSE refund_amount END,
    payment_status = CASE WHEN status IN ('awaiting_payment','awaiting_acceptance') AND payment_status = 'paid'
        AND payment_method = 'online' THEN 'refund_pending' ELSE payment_status END,
    version = version + 1
WHERE order_id = $1 AND customer_id = $2 AND version = $3 AND cancellation_state IS DISTINCT FROM 'requested'
  AND status IN ('awaiting_payment','awaiting_acceptance','accepted','ready','courier_assigned')
RETURNING *;

-- Сохранить решение заведения и события к публикации (apply_merchant_decision_and_outbox).
UPDATE orders SET status = $4,
    cancellation_state = $5, refund_amount = coalesce($6, refund_amount),
    payment_status = CASE WHEN $6 > 0 AND payment_method = 'online' AND payment_status = 'paid'
        THEN 'refund_pending' ELSE payment_status END, version = version + 1
WHERE order_id = $1 AND merchant_id = $2 AND version = $3
  AND (payment_method = 'cash' OR payment_status = 'paid')
  AND status IN ('awaiting_acceptance','accepted','ready','courier_assigned') RETURNING *;

-- Сохранить ссылку на оплату в заказе (save_order_payment_link).
UPDATE orders SET payment_id = $2, payment_url = $3, payment_version = $4
WHERE order_id = $1 AND payment_method = 'online' AND status = 'awaiting_payment' AND payment_version < $4
RETURNING order_id;

-- Обновить состояние оплаты или возврата в заказе (apply_order_payment_result).
UPDATE orders SET payment_id = $2,
    payment_status = CASE WHEN status = 'cancelled' AND payment_method = 'online' AND $3 = 'paid'
        THEN 'refund_pending' ELSE $3 END,
    refund_amount = CASE WHEN status = 'cancelled' AND payment_method = 'online' AND $3 = 'paid'
        THEN total ELSE coalesce($4, refund_amount) END,
    status = CASE WHEN status = 'awaiting_payment' AND $3 = 'paid' THEN 'awaiting_acceptance'
        WHEN status = 'awaiting_payment' AND $3 = 'declined' THEN 'payment_declined' ELSE status END,
    payment_version = $5, version = version + 1
WHERE order_id = $1 AND payment_version < $5 RETURNING *;

-- Обновить состояние доставки в заказе по версии потока delivery-events (apply_delivery_status).
UPDATE orders SET delivery_id = $2, status = $3, delivery_version = $4, version = version + 1
WHERE order_id = $1 AND delivery_version < $4 AND status NOT IN ('cancelled','rejected','delivered')
  AND (($3 = 'courier_assigned' AND status IN ('accepted','ready')) OR
       ($3 = 'picked_up' AND status IN ('ready','courier_assigned')) OR
       ($3 = 'delivered' AND status = 'picked_up'))
RETURNING order_id, status;

-- Прочитать состояние заказа для отслеживания (select_order_tracking_state).
SELECT order_id, status, delivery_id FROM orders WHERE order_id = $1 AND customer_id = $2;

-- Ключи идемпотентности HTTP-запросов.
CREATE TABLE request_dedup (
    actor_id uuid,
    operation text,
    request_key uuid,
    request_hash bytea NOT NULL,
    status_code integer,
    result jsonb,
    PRIMARY KEY (actor_id, operation, request_key)
);

-- Зарезервировать ключ запроса (reserve_request).
INSERT INTO request_dedup (actor_id, operation, request_key, request_hash) VALUES ($1,$2,$3,$4)
ON CONFLICT DO NOTHING RETURNING request_key;

-- Прочитать сохраненный ответ (select_request).
SELECT request_hash, status_code, result FROM request_dedup
WHERE actor_id = $1 AND operation = $2 AND request_key = $3 FOR UPDATE;

-- Сохранить ответ для повторов (complete_request).
UPDATE request_dedup SET status_code = $4, result = $5
WHERE actor_id = $1 AND operation = $2 AND request_key = $3 AND status_code IS NULL;

-- Исходящие события Kafka сохраняются вместе с изменением состояния.
CREATE TABLE outbox (
    sequence_no bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    event_id uuid NOT NULL UNIQUE,
    order_id uuid NOT NULL,
    topic text NOT NULL CHECK (topic IN ('order-events','payment-commands')),
    event_type text NOT NULL,
    aggregate_version bigint NOT NULL CHECK (aggregate_version > 0),
    payload jsonb NOT NULL,
    occurred_at timestamptz NOT NULL DEFAULT now(),
    sent_at timestamptz,
    UNIQUE (topic, order_id, event_type, aggregate_version)
);
CREATE INDEX outbox_pending ON outbox (sequence_no) WHERE sent_at IS NULL;
CREATE INDEX outbox_pending_by_key ON outbox (topic, order_id, sequence_no) WHERE sent_at IS NULL;

-- Записать сообщение для публикации (insert_outbox).
INSERT INTO outbox (event_id, order_id, topic, event_type, aggregate_version, payload)
VALUES ($1,$2,$3,$4,$5,$6) ON CONFLICT (topic, order_id, event_type, aggregate_version) DO NOTHING;

-- Забрать первую неотправленную запись для каждого ключа партиции в топике (select_outbox_pending).
SELECT o.* FROM outbox o WHERE o.sent_at IS NULL AND NOT EXISTS (
    SELECT 1 FROM outbox earlier WHERE earlier.sent_at IS NULL AND earlier.topic = o.topic
      AND earlier.order_id = o.order_id AND earlier.sequence_no < o.sequence_no
) ORDER BY o.sequence_no LIMIT $1::integer FOR UPDATE OF o SKIP LOCKED;

-- Отметить отправку сообщения (mark_outbox_sent).
UPDATE outbox SET sent_at = now() WHERE event_id = $1 AND sent_at IS NULL;

-- Идентификаторы обработанных событий Kafka сохраняются в транзакции с изменением состояния.
CREATE TABLE consumed_events (
    event_id uuid PRIMARY KEY
);

-- Зарегистрировать обработку сообщения (record_consumed_event).
INSERT INTO consumed_events (event_id) VALUES ($1)
ON CONFLICT DO NOTHING RETURNING event_id;
