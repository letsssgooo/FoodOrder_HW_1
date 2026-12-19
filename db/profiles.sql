-- База профилей.
CREATE TABLE addresses (
    address_id uuid PRIMARY KEY,
    customer_id uuid NOT NULL,
    formatted_address text NOT NULL,
    country char(2) NOT NULL,
    latitude double precision NOT NULL CHECK (latitude BETWEEN -90 AND 90),
    longitude double precision NOT NULL CHECK (longitude BETWEEN -180 AND 180)
);
CREATE INDEX addresses_by_customer ON addresses (customer_id, address_id);

-- Прочитать сохраненные адреса (list_delivery_addresses).
SELECT address_id, formatted_address, country, latitude, longitude
FROM addresses WHERE customer_id = $1 ORDER BY address_id;

-- Прочитать адрес доставки (select_delivery_address).
SELECT address_id, formatted_address, country, latitude, longitude
FROM addresses WHERE customer_id = $1 AND address_id = $2;

-- Записать или обновить адрес доставки по сохраненным результатам геолокации (upsert_delivery_address).
INSERT INTO addresses (address_id, customer_id, formatted_address, country, latitude, longitude)
VALUES ($1, $2, $3, $4, $5, $6)
ON CONFLICT (address_id) DO UPDATE SET formatted_address = EXCLUDED.formatted_address,
    country = EXCLUDED.country, latitude = EXCLUDED.latitude, longitude = EXCLUDED.longitude
WHERE addresses.customer_id = EXCLUDED.customer_id
RETURNING address_id, formatted_address, country, latitude, longitude;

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
