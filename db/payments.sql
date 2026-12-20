-- База платежей.
CREATE TABLE payments (
    payment_id uuid PRIMARY KEY,
    order_id uuid NOT NULL UNIQUE,
    method text NOT NULL CHECK (method IN ('online','cash')),
    amount bigint NOT NULL CHECK (amount >= 0),
    currency char(3) NOT NULL,
    country char(2),
    provider text,
    provider_payment_id text,
    provider_key uuid NOT NULL UNIQUE,
    payment_url text,
    status text NOT NULL CHECK (status IN ('pending','paid','declined')),
    version bigint NOT NULL DEFAULT 0,
    UNIQUE (provider, provider_payment_id)
);

CREATE TABLE refunds (
    refund_id uuid PRIMARY KEY,
    payment_id uuid NOT NULL UNIQUE REFERENCES payments,
    amount bigint NOT NULL CHECK (amount > 0),
    currency char(3) NOT NULL,
    provider text NOT NULL,
    provider_refund_id text,
    provider_key uuid NOT NULL UNIQUE,
    status text NOT NULL CHECK (status IN ('pending','refunded','failed')),
    UNIQUE (provider, provider_refund_id)
);

CREATE TABLE provider_callbacks (
    provider text,
    provider_event_id text,
    PRIMARY KEY (provider, provider_event_id)
);

-- Создать или найти попытку оплаты (ensure_payment_attempt).
INSERT INTO payments (payment_id, order_id, method, amount, currency, country, provider, provider_key, status)
VALUES ($1,$2,'online',$3,$4,$5,$6,$7,'pending')
ON CONFLICT (order_id) DO UPDATE SET order_id = EXCLUDED.order_id
WHERE payments.method = 'online' AND (payments.amount, payments.currency, payments.country) = ($3,$4,$5)
RETURNING *;

-- Сохранить платежную сессию и событие к публикации (save_payment_session_and_outbox).
UPDATE payments SET provider_payment_id = $2, payment_url = $3, version = version + 1
WHERE payment_id = $1 AND payment_url IS NULL AND (provider_payment_id IS NULL OR provider_payment_id = $2)
  AND status = 'pending'
RETURNING payment_id, order_id, version;

-- Зарегистрировать колбэк (record_provider_callback).
INSERT INTO provider_callbacks (provider, provider_event_id) VALUES ($1,$2)
ON CONFLICT DO NOTHING RETURNING provider_event_id;

-- Сохранить результат от провайдера и событие к публикации для оплаты (apply_payment_callback).
UPDATE payments SET status = $6, provider_payment_id = $3, version = version + 1
WHERE payment_id = $1 AND provider = $2 AND amount = $4 AND currency = $5 AND status = 'pending'
  AND (provider_payment_id IS NULL OR provider_payment_id = $3) AND $6 IN ('paid','declined')
RETURNING payment_id, order_id, version;

-- Создать или найти попытку возврата (ensure_refund_attempt).
INSERT INTO refunds (refund_id, payment_id, amount, currency, provider, provider_key, status)
SELECT $1,payment_id,$3,currency,provider,$5,'pending' FROM payments
WHERE payment_id = $2 AND status = 'paid' AND method = 'online' AND $3::bigint BETWEEN 1 AND amount AND currency = $4
ON CONFLICT (payment_id) DO UPDATE SET payment_id = EXCLUDED.payment_id
WHERE refunds.amount = EXCLUDED.amount AND refunds.currency = EXCLUDED.currency
RETURNING *;

-- Сохранить данные возврата от провайдера (save_provider_refund_reference).
UPDATE refunds SET provider_refund_id = $2 WHERE refund_id = $1 AND provider_refund_id IS NULL
RETURNING refund_id, status;

-- Сохранить результат от провайдера и событие к публикации для возврата (apply_refund_callback).
WITH saved AS (
    UPDATE refunds r SET status = $7, provider_refund_id = $3
    FROM payments p WHERE r.refund_id = $1 AND r.payment_id = p.payment_id
      AND r.provider = $2 AND p.provider_payment_id = $4 AND r.amount = $5 AND r.currency = $6
      AND r.status = 'pending' AND (r.provider_refund_id IS NULL OR r.provider_refund_id = $3)
      AND $7 IN ('refunded','failed') RETURNING r.payment_id, r.refund_id, r.amount, r.currency, r.status
)
UPDATE payments p SET version = version + 1 FROM saved s WHERE p.payment_id = s.payment_id
RETURNING p.payment_id, p.order_id, p.version, s.refund_id, s.amount, s.currency, s.status;

-- Записать оплату наличными и событие к публикации (record_cash_payment_and_outbox).
INSERT INTO payments (payment_id, order_id, method, amount, currency, provider_key, status, version)
VALUES ($1,$2,'cash',$3,$4,$5,'paid',1)
ON CONFLICT (order_id) DO NOTHING RETURNING payment_id, order_id, version;

-- Зафиксировать окончательный отказ при создании платежа у провайдера (fail_provider_payment).
UPDATE payments SET status = 'declined', version = version + 1
WHERE payment_id = $1 AND status = 'pending' AND provider_payment_id IS NULL
RETURNING payment_id, order_id, version;

-- Зафиксировать окончательный отказ провайдера создать возврат (fail_provider_refund).
WITH failed AS (
    UPDATE refunds SET status = 'failed'
    WHERE refund_id = $1 AND status = 'pending' AND provider_refund_id IS NULL
    RETURNING payment_id, refund_id, amount, currency
)
UPDATE payments p SET version = version + 1 FROM failed f WHERE p.payment_id = f.payment_id
RETURNING p.payment_id, p.order_id, p.version, f.refund_id, f.amount, f.currency;

-- События для payment-events сохраняются вместе с изменением состояния.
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
