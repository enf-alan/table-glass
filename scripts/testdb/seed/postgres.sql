-- TableGlass test data for PostgreSQL.
-- Safe to run again: it drops and rebuilds everything it creates.
-- All values are fixed (nothing random), so tests can check exact results.
SET client_min_messages = warning;

DROP SCHEMA IF EXISTS sales CASCADE;
DROP TABLE IF EXISTS order_items, orders, products, customers, all_types,
    empty_table, no_primary_key, big_table, "Weird Table" CASCADE;
DROP FUNCTION IF EXISTS customer_order_count(integer);
DROP FUNCTION IF EXISTS touch_updated_at() CASCADE;
DROP SEQUENCE IF EXISTS invoice_number;
DROP TYPE IF EXISTS order_status;
DROP TYPE IF EXISTS mood;

CREATE TYPE order_status AS ENUM ('pending', 'paid', 'shipped', 'cancelled');
CREATE TYPE mood AS ENUM ('sad', 'ok', 'happy');
CREATE SEQUENCE invoice_number START 1000 INCREMENT 5;

-- customers: 200 rows; the first five have names that are easy to get wrong.
CREATE TABLE customers (
    id          serial PRIMARY KEY,
    name        text NOT NULL,
    email       varchar(255) NOT NULL UNIQUE,
    country     char(2) NOT NULL DEFAULT 'US',
    is_active   boolean NOT NULL DEFAULT true,
    notes       text,
    created_at  timestamptz NOT NULL DEFAULT now()
);
COMMENT ON TABLE customers IS 'People who buy things';
COMMENT ON COLUMN customers.country IS 'ISO 3166-1 alpha-2 code';
INSERT INTO customers (name, email, country, is_active, notes, created_at) VALUES
    ('Ada Lovelace',          'ada@example.com',    'GB', true,  'First programmer',        '2026-01-01 09:00:00+00'),
    ('Zoë Müller',            'zoe@example.com',    'DE', true,  NULL,                      '2026-01-02 10:30:00+00'),
    ('山田太郎',               'taro@example.com',   'JP', false, '日本語のメモ',              '2026-01-03 11:45:00+00'),
    ('Seán O''Brien',         'sean@example.com',   'IE', true,  'Has an apostrophe',       '2026-01-04 12:00:00+00'),
    ('Émile "Quote" Dupont',  'emile@example.com',  'FR', true,  E'Line one\nLine two\tTab', '2026-01-05 13:15:00+00');
INSERT INTO customers (name, email, country, is_active, notes, created_at)
SELECT 'Customer ' || i,
       'customer' || i || '@example.com',
       (ARRAY['US', 'GB', 'DE', 'FR', 'JP', 'CN', 'BR', 'IN'])[1 + i % 8],
       i % 7 <> 0,
       CASE WHEN i % 5 = 0 THEN NULL ELSE 'Note for customer ' || i END,
       timestamptz '2026-01-06 00:00:00+00' + i * interval '1 hour'
FROM generate_series(6, 200) AS i;

-- products: 50 rows, with an array and a JSON column.
CREATE TABLE products (
    id          serial PRIMARY KEY,
    sku         varchar(20) NOT NULL UNIQUE,
    name        text NOT NULL,
    price       numeric(10, 2) NOT NULL CHECK (price >= 0),
    in_stock    integer NOT NULL DEFAULT 0,
    tags        text[] NOT NULL DEFAULT '{}',
    attributes  jsonb,
    created_at  timestamp NOT NULL DEFAULT now()
);
INSERT INTO products (sku, name, price, in_stock, tags, attributes, created_at)
SELECT 'SKU-' || lpad(i::text, 4, '0'),
       'Product ' || i,
       (i * 3.25)::numeric(10, 2),
       (i * 7) % 100,
       CASE i % 3 WHEN 0 THEN ARRAY['new', 'sale'] WHEN 1 THEN ARRAY['classic'] ELSE '{}'::text[] END,
       CASE WHEN i % 4 = 0 THEN NULL
            ELSE jsonb_build_object('color', (ARRAY['red', 'green', 'blue'])[1 + i % 3], 'weight_kg', i * 0.5,
                                    'dimensions', jsonb_build_object('w', i, 'h', i * 2)) END,
       timestamp '2026-02-01 08:00:00' + i * interval '1 day'
FROM generate_series(1, 50) AS i;

-- orders: 1000 rows, each belongs to a customer.
CREATE TABLE orders (
    id           serial PRIMARY KEY,
    customer_id  integer NOT NULL REFERENCES customers (id) ON DELETE CASCADE,
    status       order_status NOT NULL DEFAULT 'pending',
    total        numeric(12, 2) NOT NULL DEFAULT 0,
    placed_at    timestamptz NOT NULL,
    updated_at   timestamptz
);
CREATE INDEX orders_customer_id_idx ON orders (customer_id);
CREATE INDEX orders_status_placed_idx ON orders (status, placed_at DESC);
INSERT INTO orders (customer_id, status, total, placed_at)
SELECT 1 + (i * 7) % 200,
       (ARRAY['pending', 'paid', 'shipped', 'cancelled'])[1 + i % 4]::order_status,
       (i * 12.5)::numeric(12, 2),
       timestamptz '2026-03-01 00:00:00+00' + i * interval '37 minutes'
FROM generate_series(1, 1000) AS i;

-- order_items: a two-column primary key and two foreign keys.
CREATE TABLE order_items (
    order_id    integer NOT NULL REFERENCES orders (id) ON DELETE CASCADE,
    product_id  integer NOT NULL REFERENCES products (id),
    quantity    integer NOT NULL CHECK (quantity > 0),
    unit_price  numeric(10, 2) NOT NULL,
    PRIMARY KEY (order_id, product_id)
);
INSERT INTO order_items (order_id, product_id, quantity, unit_price)
SELECT o, 1 + (o * 3 + n * 11) % 50, 1 + (o + n) % 5, ((1 + (o * 3 + n * 11) % 50) * 3.25)::numeric(10, 2)
FROM generate_series(1, 1000) AS o, generate_series(0, 2) AS n
ON CONFLICT DO NOTHING;

-- all_types: one column per type the app must show and edit.
-- Row 1 has ordinary values, row 2 has edge values, row 3 is all NULL.
CREATE TABLE all_types (
    id              integer PRIMARY KEY,
    c_smallint      smallint,
    c_integer       integer,
    c_bigint        bigint,
    c_numeric       numeric(20, 6),
    c_real          real,
    c_double        double precision,
    c_money         money,
    c_boolean       boolean,
    c_char          char(5),
    c_varchar       varchar(50),
    c_text          text,
    c_bytea         bytea,
    c_date          date,
    c_time          time,
    c_timetz        timetz,
    c_timestamp     timestamp,
    c_timestamptz   timestamptz,
    c_interval      interval,
    c_uuid          uuid,
    c_json          json,
    c_jsonb         jsonb,
    c_xml           xml,
    c_inet          inet,
    c_cidr          cidr,
    c_macaddr       macaddr,
    c_int_array     integer[],
    c_text_array    text[],
    c_int4range     int4range,
    c_tsvector      tsvector,
    c_point         point,
    c_bit           bit(8),
    c_varbit        varbit(16),
    c_enum          mood
);
INSERT INTO all_types VALUES
    (1, 123, 123456, 1234567890123, 12345.678900, 1.5, 2.718281828459045, 19.99, true,
     'abc', 'varchar value', 'text value', '\xdeadbeef',
     '2026-12-22', '13:45:30', '13:45:30+08', '2026-12-22 13:45:30', '2026-12-22 13:45:30+00', '1 day 02:03:04',
     'a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11', '{"a": 1, "b": [1, 2]}', '{"a": 1, "b": [1, 2]}', '<a>text</a>',
     '192.168.1.10', '10.0.0.0/8', '08:00:2b:01:02:03', '{1,2,3}', '{"one","two words","with \"quote\""}',
     '[1,10)', to_tsvector('simple', 'the quick brown fox'), '(1.5,2.5)', B'10101010', B'1010', 'happy'),
    (2, -32768, -2147483648, 9223372036854775807, -0.000001, 'NaN', 'Infinity', -0.01, false,
     '', '', '', '\x',
     '0001-01-01', '00:00:00', '23:59:59.999999-12', '9999-12-31 23:59:59.999999', '1970-01-01 00:00:00+00', '-1 year',
     '00000000-0000-0000-0000-000000000000', 'null', '[]', '<empty/>',
     '::1', '::/0', 'ff:ff:ff:ff:ff:ff', '{}', '{NULL,""}',
     'empty', '', '(0,0)', B'00000000', B'', 'sad'),
    (3, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL,
     NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL);

CREATE TABLE empty_table (
    id    serial PRIMARY KEY,
    name  text NOT NULL,
    note  text DEFAULT 'default note'
);

-- No primary key and two identical rows: editing must cope with this.
CREATE TABLE no_primary_key (
    label   text,
    amount  integer
);
INSERT INTO no_primary_key VALUES ('same', 1), ('same', 1), ('other', 2), (NULL, NULL);

-- Names that need quoting everywhere.
CREATE TABLE "Weird Table" (
    "Id"                 integer PRIMARY KEY,
    "Column With Space"  text,
    "select"             text,
    "quote""inside"      text
);
INSERT INTO "Weird Table" VALUES (1, 'spaces', 'reserved word', 'quote'), (2, NULL, NULL, NULL);

-- big_table: one million rows, to test paging and speed.
CREATE TABLE big_table (
    id          integer PRIMARY KEY,
    group_id    integer NOT NULL,
    amount      numeric(12, 2) NOT NULL,
    label       text NOT NULL,
    created_at  timestamp NOT NULL
);
INSERT INTO big_table
SELECT i, i % 1000, (i * 1.5)::numeric(12, 2), 'row ' || i, timestamp '2026-01-01 00:00:00' + i * interval '1 second'
FROM generate_series(1, 1000000) AS i;
CREATE INDEX big_table_group_id_idx ON big_table (group_id);

CREATE VIEW active_customers AS
    SELECT id, name, email, country FROM customers WHERE is_active;

CREATE MATERIALIZED VIEW order_totals AS
    SELECT customer_id, count(*) AS order_count, sum(total) AS total_spent
    FROM orders GROUP BY customer_id;

CREATE FUNCTION customer_order_count(wanted_customer integer) RETURNS bigint
    LANGUAGE sql STABLE
    AS $$ SELECT count(*) FROM orders WHERE customer_id = wanted_customer $$;

CREATE FUNCTION touch_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    NEW.updated_at := now();
    RETURN NEW;
END
$$;
CREATE TRIGGER orders_touch_updated_at BEFORE UPDATE ON orders
    FOR EACH ROW EXECUTE FUNCTION touch_updated_at();

-- A second schema, to test the schema list.
CREATE SCHEMA sales;
CREATE TABLE sales.regions (
    code  char(2) PRIMARY KEY,
    name  text NOT NULL
);
INSERT INTO sales.regions VALUES ('EU', 'Europe'), ('NA', 'North America'), ('AS', 'Asia');

ANALYZE;

-- A second database, to test switching databases.
SELECT 'CREATE DATABASE tableglass_other' WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'tableglass_other') \gexec
\connect tableglass_other
SET client_min_messages = warning;
DROP TABLE IF EXISTS notes;
CREATE TABLE notes (id serial PRIMARY KEY, body text NOT NULL);
INSERT INTO notes (body) VALUES ('This table lives in the second database.');
