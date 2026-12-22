-- TableGlass test data for SQLite. up.sh deletes the file first, then runs this.
-- All values are fixed (nothing random), so tests can check exact results.
PRAGMA foreign_keys = ON;
BEGIN;

CREATE TABLE customers (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    name        TEXT NOT NULL,
    email       TEXT NOT NULL UNIQUE,
    country     TEXT NOT NULL DEFAULT 'US',
    is_active   INTEGER NOT NULL DEFAULT 1,
    notes       TEXT,
    created_at  TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
INSERT INTO customers (name, email, country, is_active, notes, created_at) VALUES
    ('Ada Lovelace',          'ada@example.com',   'GB', 1, 'First programmer',  '2026-01-01 09:00:00'),
    ('Zoë Müller',            'zoe@example.com',   'DE', 1, NULL,                '2026-01-02 10:30:00'),
    ('山田太郎',               'taro@example.com',  'JP', 0, '日本語のメモ',        '2026-01-03 11:45:00'),
    ('Seán O''Brien',         'sean@example.com',  'IE', 1, 'Has an apostrophe', '2026-01-04 12:00:00'),
    ('Émile "Quote" Dupont',  'emile@example.com', 'FR', 1, 'Line one' || char(10) || 'Line two' || char(9) || 'Tab', '2026-01-05 13:15:00');
WITH RECURSIVE numbers(n) AS (SELECT 6 UNION ALL SELECT n + 1 FROM numbers WHERE n < 200)
INSERT INTO customers (name, email, country, is_active, notes, created_at)
SELECT 'Customer ' || n,
       'customer' || n || '@example.com',
       substr('USGBDEFRJPCNBRIN', 1 + (n % 8) * 2, 2),
       n % 7 <> 0,
       CASE WHEN n % 5 = 0 THEN NULL ELSE 'Note for customer ' || n END,
       datetime('2026-01-06 00:00:00', '+' || n || ' hours')
FROM numbers;

CREATE TABLE products (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    sku         TEXT NOT NULL UNIQUE,
    name        TEXT NOT NULL,
    price       NUMERIC NOT NULL CHECK (price >= 0),
    in_stock    INTEGER NOT NULL DEFAULT 0,
    attributes  TEXT,
    created_at  TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < 50)
INSERT INTO products (sku, name, price, in_stock, attributes, created_at)
SELECT 'SKU-' || printf('%04d', n),
       'Product ' || n,
       n * 3.25,
       (n * 7) % 100,
       CASE WHEN n % 4 = 0 THEN NULL
            ELSE json_object('color', substr('red  greenblue ', 1 + (n % 3) * 5, 5), 'weight_kg', n * 0.5) END,
       datetime('2026-02-01 08:00:00', '+' || n || ' days')
FROM numbers;

CREATE TABLE orders (
    id           INTEGER PRIMARY KEY AUTOINCREMENT,
    customer_id  INTEGER NOT NULL REFERENCES customers (id) ON DELETE CASCADE,
    status       TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'paid', 'shipped', 'cancelled')),
    total        NUMERIC NOT NULL DEFAULT 0,
    placed_at    TEXT NOT NULL,
    updated_at   TEXT
);
CREATE INDEX orders_customer_id_idx ON orders (customer_id);
CREATE INDEX orders_status_placed_idx ON orders (status, placed_at DESC);
WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < 1000)
INSERT INTO orders (customer_id, status, total, placed_at)
SELECT 1 + (n * 7) % 200,
       CASE n % 4 WHEN 0 THEN 'pending' WHEN 1 THEN 'paid' WHEN 2 THEN 'shipped' ELSE 'cancelled' END,
       n * 12.5,
       datetime('2026-03-01 00:00:00', '+' || (n * 37) || ' minutes')
FROM numbers;

CREATE TABLE order_items (
    order_id    INTEGER NOT NULL REFERENCES orders (id) ON DELETE CASCADE,
    product_id  INTEGER NOT NULL REFERENCES products (id),
    quantity    INTEGER NOT NULL CHECK (quantity > 0),
    unit_price  NUMERIC NOT NULL,
    PRIMARY KEY (order_id, product_id)
) WITHOUT ROWID;
INSERT OR IGNORE INTO order_items (order_id, product_id, quantity, unit_price)
SELECT o.id, 1 + (o.id * 3 + k.n * 11) % 50, 1 + (o.id + k.n) % 5, (1 + (o.id * 3 + k.n * 11) % 50) * 3.25
FROM orders o, (SELECT 0 AS n UNION ALL SELECT 1 UNION ALL SELECT 2) k;

-- SQLite stores by value, not by column type: row 4 puts text in a number column on purpose.
CREATE TABLE all_types (
    id          INTEGER PRIMARY KEY,
    c_integer   INTEGER,
    c_real      REAL,
    c_text      TEXT,
    c_blob      BLOB,
    c_numeric   NUMERIC,
    c_boolean   BOOLEAN,
    c_date      DATE,
    c_datetime  DATETIME,
    c_json      JSON,
    c_untyped
);
INSERT INTO all_types VALUES
    (1, 123456, 2.718281828459045, 'text value', x'DEADBEEF', 12345.6789, 1, '2026-12-22', '2026-12-22 13:45:30', '{"a": 1, "b": [1, 2]}', 'anything'),
    (2, -9223372036854775808, -0.000001, '', x'', 0, 0, '0001-01-01', '9999-12-31 23:59:59', '[]', 42),
    (3, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL),
    (4, 'text in an integer column', 'not a number', 12345, 'text in a blob column', 'abc', 'maybe', 20261222, 1798000000, 'not json', x'00FF');

CREATE TABLE empty_table (
    id    INTEGER PRIMARY KEY AUTOINCREMENT,
    name  TEXT NOT NULL,
    note  TEXT DEFAULT 'default note'
);

CREATE TABLE no_primary_key (
    label   TEXT,
    amount  INTEGER
);
INSERT INTO no_primary_key VALUES ('same', 1), ('same', 1), ('other', 2), (NULL, NULL);

CREATE TABLE "Weird Table" (
    "Id"                 INTEGER PRIMARY KEY,
    "Column With Space"  TEXT,
    "select"             TEXT,
    "quote""inside"      TEXT
);
INSERT INTO "Weird Table" VALUES (1, 'spaces', 'reserved word', 'quote'), (2, NULL, NULL, NULL);

CREATE TABLE big_table (
    id          INTEGER PRIMARY KEY,
    group_id    INTEGER NOT NULL,
    amount      NUMERIC NOT NULL,
    label       TEXT NOT NULL,
    created_at  TEXT NOT NULL
);
WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < 1000000)
INSERT INTO big_table
SELECT n, n % 1000, n * 1.5, 'row ' || n, datetime('2026-01-01 00:00:00', '+' || n || ' seconds')
FROM numbers;
CREATE INDEX big_table_group_id_idx ON big_table (group_id);

CREATE VIEW active_customers AS
    SELECT id, name, email, country FROM customers WHERE is_active = 1;

CREATE TRIGGER orders_touch_updated_at AFTER UPDATE OF status, total ON orders
BEGIN
    UPDATE orders SET updated_at = CURRENT_TIMESTAMP WHERE id = NEW.id;
END;

COMMIT;
ANALYZE;
