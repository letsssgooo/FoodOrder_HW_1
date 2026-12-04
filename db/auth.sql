-- База учетных записей.
CREATE TABLE accounts (
    account_id uuid PRIMARY KEY,
    login text NOT NULL UNIQUE,
    password_hash text NOT NULL
);

CREATE TABLE account_roles (
    account_id uuid REFERENCES accounts,
    role text CHECK (role IN ('customer', 'merchant', 'courier')),
    PRIMARY KEY (account_id, role)
);

CREATE TABLE merchant_memberships (
    account_id uuid REFERENCES accounts,
    merchant_id uuid,
    PRIMARY KEY (account_id, merchant_id)
);

-- Прочитать учетную запись и роли (select_account).
SELECT a.account_id, a.password_hash,
       ARRAY(SELECT role FROM account_roles WHERE account_id = a.account_id ORDER BY role) AS roles,
       ARRAY(SELECT merchant_id FROM merchant_memberships WHERE account_id = a.account_id) AS merchant_ids
FROM accounts a WHERE a.login = $1;
