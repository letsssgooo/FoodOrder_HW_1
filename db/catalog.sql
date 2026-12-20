-- База каталога.
CREATE TABLE merchants (
    merchant_id uuid PRIMARY KEY,
    name text NOT NULL,
    pickup_address text NOT NULL,
    currency char(3) NOT NULL,
    active boolean NOT NULL DEFAULT true,
    search_document tsvector GENERATED ALWAYS AS (to_tsvector('simple', name)) STORED
);
CREATE INDEX merchants_search ON merchants USING gin (search_document);

-- Координаты вершин в порядке longitude, latitude.
CREATE TABLE delivery_zones (
    zone_id uuid PRIMARY KEY,
    merchant_id uuid NOT NULL REFERENCES merchants,
    area polygon NOT NULL,
    delivery_fee bigint NOT NULL CHECK (delivery_fee >= 0),
    active boolean NOT NULL DEFAULT true
);
CREATE INDEX active_zones_spatial ON delivery_zones USING gist ((box(area))) WHERE active;
CREATE INDEX active_zones_by_merchant ON delivery_zones (merchant_id, zone_id) WHERE active;

CREATE TABLE items (
    item_id uuid PRIMARY KEY,
    merchant_id uuid NOT NULL REFERENCES merchants,
    name text NOT NULL,
    price bigint NOT NULL CHECK (price >= 0),
    available boolean NOT NULL,
    photo_key text,
    search_document tsvector GENERATED ALWAYS AS (to_tsvector('simple', name)) STORED
);
CREATE INDEX items_by_merchant_page ON items (merchant_id, item_id);
CREATE INDEX available_items_search ON items USING gin (search_document) WHERE available;

-- Найти заведения и товары в зоне доставки (select_catalog_matches_in_zone).
WITH eligible AS (
    SELECT DISTINCT m.merchant_id, m.name, m.currency
    FROM merchants m JOIN delivery_zones z USING (merchant_id)
    WHERE m.active AND z.active AND box(z.area) @> $1::point AND z.area @> $1
), matches AS (
    SELECT 'merchant'::text AS kind, m.merchant_id AS id, m.merchant_id, m.name,
        NULL::bigint AS price, m.currency, NULL::boolean AS available, NULL::text AS photo_key
    FROM eligible m JOIN merchants original USING (merchant_id)
    WHERE nullif($2, '') IS NULL OR original.search_document @@ websearch_to_tsquery('simple', $2)
    UNION ALL
    SELECT 'item', i.item_id, i.merchant_id, i.name, i.price, m.currency, i.available, i.photo_key
    FROM items i JOIN eligible m USING (merchant_id)
    WHERE i.available AND nullif($2, '') IS NOT NULL AND i.search_document @@ websearch_to_tsquery('simple', $2)
)
SELECT * FROM matches WHERE $3::text IS NULL OR (kind, id) > ($3, $4)
ORDER BY kind, id LIMIT $5::integer;

-- Прочитать страницу меню из базы (select_menu_page).
SELECT i.item_id, i.name, i.price, m.currency, i.available, i.photo_key
FROM items i JOIN merchants m USING (merchant_id)
WHERE i.merchant_id = $1 AND m.active AND ($2::uuid IS NULL OR i.item_id > $2)
ORDER BY i.item_id LIMIT $3::integer;

-- Прочитать цены и наличие из базы (select_item_quotes).
SELECT m.currency, z.delivery_fee, i.item_id, i.price, i.available
FROM merchants m
LEFT JOIN LATERAL (
    SELECT delivery_fee FROM delivery_zones
    WHERE merchant_id = m.merchant_id AND active AND box(area) @> $3::point AND area @> $3
    ORDER BY zone_id LIMIT 1
) z ON true
LEFT JOIN items i ON i.merchant_id = m.merchant_id AND i.item_id = ANY ($2)
WHERE m.merchant_id = $1 AND m.active;

-- Прочитать позиции и зону доставки для проверки заказа (select_checkout_items_and_zone).
SELECT m.currency, m.pickup_address, z.zone_id, z.delivery_fee, i.item_id, i.price, i.available
FROM merchants m
JOIN LATERAL (
    SELECT zone_id, delivery_fee FROM delivery_zones
    WHERE merchant_id = m.merchant_id AND active AND box(area) @> $3::point AND area @> $3
    ORDER BY zone_id LIMIT 1
) z ON true
LEFT JOIN items i ON i.merchant_id = m.merchant_id AND i.item_id = ANY ($2)
WHERE m.merchant_id = $1 AND m.active;

-- Обновить позицию каталога в базе (update_catalog_item).
UPDATE items SET price = coalesce($3, price), available = coalesce($4, available)
WHERE item_id = $1 AND merchant_id = $2 RETURNING *;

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
