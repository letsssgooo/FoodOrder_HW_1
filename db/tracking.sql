-- База отслеживания.
CREATE TABLE tracked_deliveries (
    delivery_id uuid PRIMARY KEY,
    order_id uuid NOT NULL UNIQUE,
    courier_id uuid NOT NULL,
    destination point NOT NULL,
    event_version bigint NOT NULL,
    eta timestamptz,
    eta_calculated_at timestamptz,
    eta_position_measured_at timestamptz,
    closed_at timestamptz
);
CREATE INDEX tracked_deliveries_by_close_time ON tracked_deliveries (closed_at) WHERE closed_at IS NOT NULL;

CREATE TABLE courier_positions (
    delivery_id uuid REFERENCES tracked_deliveries,
    position_id uuid,
    latitude double precision NOT NULL CHECK (latitude BETWEEN -90 AND 90),
    longitude double precision NOT NULL CHECK (longitude BETWEEN -180 AND 180),
    measured_at timestamptz NOT NULL,
    stored_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (delivery_id, position_id)
);
CREATE INDEX positions_latest ON courier_positions (delivery_id, measured_at DESC, position_id DESC);

-- Записать или обновить активную доставку при назначении курьера (upsert_active_delivery).
INSERT INTO tracked_deliveries (delivery_id, order_id, courier_id, destination, event_version)
VALUES ($1,$2,$3,$4,$5)
ON CONFLICT (delivery_id) DO UPDATE SET courier_id = EXCLUDED.courier_id, destination = EXCLUDED.destination,
    event_version = EXCLUDED.event_version
WHERE tracked_deliveries.event_version < EXCLUDED.event_version AND tracked_deliveries.closed_at IS NULL;

-- Обновить состояние отслеживания доставки (update_tracked_delivery).
UPDATE tracked_deliveries SET event_version = $2,
    closed_at = CASE WHEN $3::text IN ('delivered','cancelled') THEN $4 ELSE closed_at END
WHERE delivery_id = $1 AND event_version < $2 AND closed_at IS NULL
  AND $3 IN ('picked_up','delivered','cancelled');

-- Записать координаты курьера в историю после проверки назначения (insert_courier_position).
WITH authorized AS (
    SELECT delivery_id, destination FROM tracked_deliveries
    WHERE delivery_id = $1 AND courier_id = $2 AND closed_at IS NULL FOR SHARE
)
INSERT INTO courier_positions (delivery_id, position_id, latitude, longitude, measured_at)
SELECT delivery_id,$3,$4,$5,$6 FROM authorized
ON CONFLICT DO NOTHING
RETURNING delivery_id, position_id, stored_at, (SELECT destination FROM authorized) AS destination;

-- Прочитать ранее принятую точку для проверки безопасного повтора (select_position).
SELECT p.* FROM courier_positions p JOIN tracked_deliveries d USING (delivery_id)
WHERE p.delivery_id = $1 AND d.courier_id = $2 AND p.position_id = $3;

-- Сохранить прогноз прибытия (save_delivery_eta).
UPDATE tracked_deliveries SET eta = $2, eta_calculated_at = $3, eta_position_measured_at = $4
WHERE delivery_id = $1 AND closed_at IS NULL AND
    (eta_calculated_at IS NULL OR (eta_position_measured_at, eta_calculated_at) < ($4, $3))
RETURNING eta, eta_calculated_at;

-- Прочитать активную доставку курьера и сохраненный прогноз (select_active_delivery_for_courier).
SELECT delivery_id, eta, eta_calculated_at FROM tracked_deliveries
WHERE delivery_id = $1 AND courier_id = $2 AND closed_at IS NULL;

-- Прочитать последнюю точку и прогноз из базы после проверки доступа к заказу (select_latest_position_and_eta).
SELECT d.delivery_id, p.position_id, p.latitude, p.longitude, p.measured_at,
    d.eta, d.eta_calculated_at, d.eta_position_measured_at
FROM tracked_deliveries d LEFT JOIN LATERAL (
    SELECT position_id, latitude, longitude, measured_at FROM courier_positions
    WHERE delivery_id = d.delivery_id ORDER BY measured_at DESC, position_id DESC LIMIT 1
) p ON true WHERE d.delivery_id = $1 AND (d.closed_at IS NULL OR d.closed_at > now() - interval '24 hours');

-- Удалить историю координат через 24 часа после завершения или отмены доставки (purge_expired_positions).
WITH expired AS (
    SELECT p.delivery_id, p.position_id FROM courier_positions p JOIN tracked_deliveries d USING (delivery_id)
    WHERE d.closed_at <= now() - interval '24 hours' LIMIT $1::integer FOR UPDATE OF p SKIP LOCKED
)
DELETE FROM courier_positions p USING expired e WHERE (p.delivery_id, p.position_id) = (e.delivery_id, e.position_id);

-- Идентификаторы обработанных событий Kafka сохраняются в транзакции с изменением состояния.
CREATE TABLE consumed_events (
    event_id uuid PRIMARY KEY
);

-- Зарегистрировать обработку сообщения (record_consumed_event).
INSERT INTO consumed_events (event_id) VALUES ($1)
ON CONFLICT DO NOTHING RETURNING event_id;
