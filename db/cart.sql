-- База корзин.
CREATE TABLE carts (
    cart_id uuid PRIMARY KEY,
    customer_id uuid NOT NULL,
    merchant_id uuid NOT NULL,
    version bigint NOT NULL DEFAULT 0 CHECK (version >= 0),
    currency char(3) NOT NULL,
    goods_subtotal bigint NOT NULL DEFAULT 0 CHECK (goods_subtotal >= 0),
    delivery_fee bigint CHECK (delivery_fee >= 0),
    total bigint GENERATED ALWAYS AS (goods_subtotal + delivery_fee) STORED
);

CREATE TABLE cart_items (
    cart_id uuid REFERENCES carts ON DELETE CASCADE,
    item_id uuid,
    quantity integer NOT NULL CHECK (quantity > 0),
    unit_price bigint NOT NULL CHECK (unit_price >= 0),
    available boolean NOT NULL,
    PRIMARY KEY (cart_id, item_id)
);

-- Прочитать корзину (select_cart).
SELECT c.*, coalesce(jsonb_agg(to_jsonb(i) - 'cart_id' ORDER BY i.item_id)
    FILTER (WHERE i.item_id IS NOT NULL), '[]'::jsonb) AS items
FROM carts c LEFT JOIN cart_items i USING (cart_id)
WHERE c.cart_id = $1 AND c.customer_id = $2 GROUP BY c.cart_id;

-- Создать пустую корзину при первом изменении (init_cart).
INSERT INTO carts (cart_id, customer_id, merchant_id, currency)
VALUES ($1, $2, $3, $4) ON CONFLICT (cart_id) DO NOTHING;

-- Сохранить корзину (save_cart).
UPDATE carts SET version = version + 1, goods_subtotal = $6, delivery_fee = $7
WHERE cart_id = $1 AND customer_id = $2 AND merchant_id = $3 AND version = $4 AND currency = $5
RETURNING cart_id, version, goods_subtotal, delivery_fee, total;

-- Заменить позиции сохраненной корзины (replace_cart_items).
WITH incoming AS MATERIALIZED (
    SELECT * FROM jsonb_to_recordset($2) AS x(item_id uuid, quantity integer, unit_price bigint, available boolean)
), removed AS (
    DELETE FROM cart_items i WHERE i.cart_id = $1 AND NOT EXISTS (SELECT 1 FROM incoming n WHERE n.item_id = i.item_id)
)
INSERT INTO cart_items SELECT $1, item_id, quantity, unit_price, available FROM incoming
ON CONFLICT (cart_id, item_id) DO UPDATE SET quantity = EXCLUDED.quantity,
    unit_price = EXCLUDED.unit_price, available = EXCLUDED.available;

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
