-- База доставок.
CREATE TABLE courier_availability (
    courier_id uuid PRIMARY KEY,
    zone_id uuid NOT NULL,
    available boolean NOT NULL,
    version bigint NOT NULL CHECK (version >= 0),
    updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX available_couriers_by_zone ON courier_availability (zone_id, updated_at, courier_id) WHERE available;

CREATE TABLE deliveries (
    delivery_id uuid PRIMARY KEY,
    order_id uuid NOT NULL UNIQUE,
    zone_id uuid NOT NULL,
    pickup_address text NOT NULL,
    handover_address text NOT NULL,
    handover_point point NOT NULL,
    payment_method text NOT NULL CHECK (payment_method IN ('online','cash')),
    collect_amount bigint NOT NULL CHECK (collect_amount >= 0),
    currency char(3) NOT NULL,
    stage text NOT NULL DEFAULT 'offering' CHECK (stage IN ('offering','assigned','picked_up','delivered','cancelled')),
    ready_for_pickup boolean NOT NULL DEFAULT false,
    courier_id uuid REFERENCES courier_availability,
    version bigint NOT NULL DEFAULT 1,
    order_version bigint NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX one_active_delivery_per_courier ON deliveries (courier_id)
    WHERE stage IN ('assigned','picked_up');
CREATE INDEX deliveries_to_offer ON deliveries (created_at, delivery_id) WHERE stage = 'offering';

CREATE TABLE offers (
    offer_id uuid PRIMARY KEY,
    delivery_id uuid NOT NULL REFERENCES deliveries,
    courier_id uuid NOT NULL REFERENCES courier_availability,
    status text NOT NULL CHECK (status IN ('pending','accepted','declined','expired','cancelled')),
    expires_at timestamptz NOT NULL DEFAULT (statement_timestamp() + interval '2 minutes'),
    UNIQUE (delivery_id, courier_id)
);
CREATE UNIQUE INDEX one_pending_offer_per_delivery ON offers (delivery_id) WHERE status = 'pending';
CREATE UNIQUE INDEX one_pending_offer_per_courier ON offers (courier_id) WHERE status = 'pending';

-- Обновить доступность курьера (upsert_courier_availability).
INSERT INTO courier_availability (courier_id, zone_id, available, version) VALUES ($1,$2,$3,$4)
ON CONFLICT (courier_id) DO UPDATE SET zone_id = EXCLUDED.zone_id, available = EXCLUDED.available,
    version = EXCLUDED.version, updated_at = now() WHERE courier_availability.version < EXCLUDED.version
RETURNING courier_id, zone_id, available, version;

-- Прочитать доступность курьера (select_courier_availability).
SELECT courier_id, zone_id, available, version FROM courier_availability WHERE courier_id = $1;

-- Создать доставку и первое предложение (create_delivery_and_first_offer).
INSERT INTO deliveries (delivery_id, order_id, zone_id, pickup_address, handover_address, handover_point,
    payment_method, collect_amount, currency, order_version)
VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)
ON CONFLICT (order_id) DO NOTHING RETURNING delivery_id;

-- Захватить доставку перед изменением предложения, назначения или этапа (lock_delivery).
SELECT * FROM deliveries WHERE delivery_id = $1 FOR UPDATE;

-- Создать предложение следующему доступному кандидату под блокировкой доставки (offer_next_courier).
WITH candidate AS (
    SELECT c.courier_id FROM courier_availability c JOIN deliveries d ON d.zone_id = c.zone_id
    WHERE d.delivery_id = $1 AND d.stage = 'offering' AND d.courier_id IS NULL AND c.available
      AND NOT EXISTS (SELECT 1 FROM offers o WHERE o.delivery_id = d.delivery_id AND o.status = 'pending')
      AND NOT EXISTS (SELECT 1 FROM offers o WHERE o.delivery_id = d.delivery_id AND o.courier_id = c.courier_id)
      AND NOT EXISTS (SELECT 1 FROM offers o WHERE o.courier_id = c.courier_id AND o.status = 'pending')
      AND NOT EXISTS (SELECT 1 FROM deliveries active WHERE active.courier_id = c.courier_id AND active.stage IN ('assigned','picked_up'))
    ORDER BY c.updated_at, c.courier_id LIMIT 1 FOR UPDATE OF c SKIP LOCKED
)
INSERT INTO offers (offer_id, delivery_id, courier_id, status)
SELECT $2,$1,courier_id,'pending' FROM candidate
ON CONFLICT DO NOTHING RETURNING *;

-- Прочитать активное предложение курьера (select_active_offer_for_courier).
SELECT o.*, d.order_id, d.zone_id FROM offers o JOIN deliveries d USING (delivery_id)
WHERE o.courier_id = $1 AND o.status = 'pending' AND d.stage = 'offering'
  AND o.expires_at > statement_timestamp();

-- Сохранить ответ на предложение и назначение курьера (resolve_offer_and_assign_courier).
UPDATE offers SET status = $3 WHERE offer_id = $1 AND courier_id = $2 AND status = 'pending'
  AND expires_at > statement_timestamp() AND $3 IN ('accepted','declined')
RETURNING delivery_id, courier_id;

-- Сохранить назначение курьера (assign_courier).
UPDATE deliveries SET courier_id = $2, stage = 'assigned', version = version + 1
WHERE delivery_id = $1 AND stage = 'offering' AND courier_id IS NULL
RETURNING *;

-- Закрыть предложение и создать следующее (expire_offer_and_create_next).
UPDATE offers SET status = 'expired' WHERE delivery_id = $1 AND status = 'pending'
  AND expires_at <= statement_timestamp()
RETURNING courier_id;

-- Найти доставки для повторного подбора (select_deliveries_for_offer).
SELECT d.delivery_id FROM deliveries d
LEFT JOIN offers o ON o.delivery_id = d.delivery_id AND o.status = 'pending'
WHERE d.stage = 'offering' AND (o.offer_id IS NULL OR o.expires_at <= statement_timestamp())
ORDER BY d.created_at, d.delivery_id LIMIT $1::integer FOR UPDATE OF d SKIP LOCKED;

-- Сохранить этап доставки и события к публикации (save_delivery_stage_and_outbox).
UPDATE deliveries SET stage = $3, version = version + 1
WHERE delivery_id = $1 AND courier_id = $2
  AND (($3 = 'picked_up' AND stage = 'assigned' AND ready_for_pickup) OR
       ($3 = 'delivered' AND stage = 'picked_up' AND (payment_method = 'online' OR $4)))
RETURNING *;

-- Обновить этап доставки по событию заказа (apply_delivery_order_state).
UPDATE deliveries SET order_version = $2, ready_for_pickup = CASE WHEN $3 THEN ready_for_pickup ELSE true END,
    stage = CASE WHEN $3 THEN 'cancelled' ELSE stage END, version = version + 1
WHERE order_id = $1 AND order_version < $2 AND stage NOT IN ('delivered','cancelled') RETURNING *;

-- Отменить активные предложения (cancel_pending_offers).
UPDATE offers SET status = 'cancelled' WHERE delivery_id = $1 AND status = 'pending';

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

-- События для delivery-events сохраняются вместе с изменением состояния.
CREATE TABLE outbox (
    sequence_no bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    event_id uuid NOT NULL UNIQUE,
    order_id uuid NOT NULL,
    event_type text NOT NULL,
    aggregate_version bigint NOT NULL CHECK (aggregate_version > 0),
    payload jsonb NOT NULL,
    occurred_at timestamptz NOT NULL DEFAULT now(),
    sent_at timestamptz,
    UNIQUE (order_id, event_type, aggregate_version)
);
CREATE INDEX outbox_pending ON outbox (sequence_no) WHERE sent_at IS NULL;
CREATE INDEX outbox_pending_by_key ON outbox (order_id, sequence_no) WHERE sent_at IS NULL;

-- Записать сообщение для публикации (insert_outbox).
INSERT INTO outbox (event_id, order_id, event_type, aggregate_version, payload)
VALUES ($1,$2,$3,$4,$5) ON CONFLICT (order_id, event_type, aggregate_version) DO NOTHING;

-- Забрать первую неотправленную запись для каждого ключа партиции в топике (select_outbox_pending).
SELECT o.* FROM outbox o WHERE o.sent_at IS NULL AND NOT EXISTS (
    SELECT 1 FROM outbox earlier WHERE earlier.sent_at IS NULL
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
