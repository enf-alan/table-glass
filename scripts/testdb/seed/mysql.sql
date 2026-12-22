-- TableGlass test data for MySQL and MariaDB (the same file serves both).
-- Safe to run again: it drops and rebuilds everything it creates.
-- All values are fixed (nothing random), so tests can check exact results.
SET NAMES utf8mb4;
SET FOREIGN_KEY_CHECKS = 0;
DROP VIEW IF EXISTS active_customers;
DROP PROCEDURE IF EXISTS orders_for_customer;
DROP FUNCTION IF EXISTS customer_order_count;
DROP TABLE IF EXISTS order_items, orders, products, customers, all_types,
    empty_table, no_primary_key, big_table, `Weird Table`, digits;
SET FOREIGN_KEY_CHECKS = 1;

-- Helper to generate rows: digits 0-9, cross-joined to count as far as needed.
CREATE TABLE digits (d INT PRIMARY KEY);
INSERT INTO digits VALUES (0), (1), (2), (3), (4), (5), (6), (7), (8), (9);

-- customers: 200 rows; the first five have names that are easy to get wrong.
CREATE TABLE customers (
    id          INT AUTO_INCREMENT PRIMARY KEY,
    name        VARCHAR(255) NOT NULL,
    email       VARCHAR(255) NOT NULL UNIQUE,
    country     CHAR(2) NOT NULL DEFAULT 'US' COMMENT 'ISO 3166-1 alpha-2 code',
    is_active   TINYINT(1) NOT NULL DEFAULT 1,
    notes       TEXT,
    created_at  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COMMENT = 'People who buy things';
INSERT INTO customers (name, email, country, is_active, notes, created_at) VALUES
    ('Ada Lovelace',          'ada@example.com',   'GB', 1, 'First programmer',          '2026-01-01 09:00:00'),
    ('Zoë Müller',            'zoe@example.com',   'DE', 1, NULL,                        '2026-01-02 10:30:00'),
    ('山田太郎',               'taro@example.com',  'JP', 0, '日本語のメモ',                '2026-01-03 11:45:00'),
    ('Seán O''Brien',         'sean@example.com',  'IE', 1, 'Has an apostrophe',         '2026-01-04 12:00:00'),
    ('Émile "Quote" Dupont',  'emile@example.com', 'FR', 1, 'Line one\nLine two\tTab',   '2026-01-05 13:15:00');
INSERT INTO customers (name, email, country, is_active, notes, created_at)
SELECT CONCAT('Customer ', n),
       CONCAT('customer', n, '@example.com'),
       ELT(1 + n % 8, 'US', 'GB', 'DE', 'FR', 'JP', 'CN', 'BR', 'IN'),
       n % 7 <> 0,
       IF(n % 5 = 0, NULL, CONCAT('Note for customer ', n)),
       TIMESTAMPADD(HOUR, n, '2026-01-06 00:00:00')
FROM (SELECT a.d + b.d * 10 + c.d * 100 AS n FROM digits a, digits b, digits c) numbers
WHERE n BETWEEN 6 AND 200
ORDER BY n;

-- products: 50 rows, with a JSON column.
CREATE TABLE products (
    id          INT AUTO_INCREMENT PRIMARY KEY,
    sku         VARCHAR(20) NOT NULL UNIQUE,
    name        VARCHAR(255) NOT NULL,
    price       DECIMAL(10, 2) NOT NULL,
    in_stock    INT NOT NULL DEFAULT 0,
    attributes  JSON,
    created_at  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4;
INSERT INTO products (sku, name, price, in_stock, attributes, created_at)
SELECT CONCAT('SKU-', LPAD(n, 4, '0')),
       CONCAT('Product ', n),
       n * 3.25,
       (n * 7) % 100,
       IF(n % 4 = 0, NULL, JSON_OBJECT('color', ELT(1 + n % 3, 'red', 'green', 'blue'), 'weight_kg', n * 0.5)),
       TIMESTAMPADD(DAY, n, '2026-02-01 08:00:00')
FROM (SELECT a.d + b.d * 10 AS n FROM digits a, digits b) numbers
WHERE n BETWEEN 1 AND 50
ORDER BY n;

-- orders: 1000 rows, each belongs to a customer.
CREATE TABLE orders (
    id           INT AUTO_INCREMENT PRIMARY KEY,
    customer_id  INT NOT NULL,
    status       ENUM('pending', 'paid', 'shipped', 'cancelled') NOT NULL DEFAULT 'pending',
    total        DECIMAL(12, 2) NOT NULL DEFAULT 0,
    placed_at    DATETIME NOT NULL,
    updated_at   TIMESTAMP NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
    KEY orders_customer_id_idx (customer_id),
    KEY orders_status_placed_idx (status, placed_at),
    CONSTRAINT orders_customer_fk FOREIGN KEY (customer_id) REFERENCES customers (id) ON DELETE CASCADE
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4;
INSERT INTO orders (customer_id, status, total, placed_at)
SELECT 1 + (n * 7) % 200,
       ELT(1 + n % 4, 'pending', 'paid', 'shipped', 'cancelled'),
       n * 12.5,
       TIMESTAMPADD(MINUTE, n * 37, '2026-03-01 00:00:00')
FROM (SELECT a.d + b.d * 10 + c.d * 100 + e.d * 1000 AS n FROM digits a, digits b, digits c, digits e) numbers
WHERE n BETWEEN 1 AND 1000
ORDER BY n;

-- order_items: a two-column primary key and two foreign keys.
CREATE TABLE order_items (
    order_id    INT NOT NULL,
    product_id  INT NOT NULL,
    quantity    INT NOT NULL,
    unit_price  DECIMAL(10, 2) NOT NULL,
    PRIMARY KEY (order_id, product_id),
    CONSTRAINT order_items_order_fk FOREIGN KEY (order_id) REFERENCES orders (id) ON DELETE CASCADE,
    CONSTRAINT order_items_product_fk FOREIGN KEY (product_id) REFERENCES products (id)
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4;
INSERT IGNORE INTO order_items (order_id, product_id, quantity, unit_price)
SELECT o.id, 1 + (o.id * 3 + k.d * 11) % 50, 1 + (o.id + k.d) % 5, (1 + (o.id * 3 + k.d * 11) % 50) * 3.25
FROM orders o, digits k
WHERE k.d < 3;

-- all_types: one column per type the app must show and edit.
-- Row 1 has ordinary values, row 2 has edge values, row 3 is all NULL.
CREATE TABLE all_types (
    id             INT PRIMARY KEY,
    c_tinyint      TINYINT,
    c_smallint     SMALLINT,
    c_mediumint    MEDIUMINT,
    c_int          INT,
    c_bigint       BIGINT,
    c_unsigned     BIGINT UNSIGNED,
    c_decimal      DECIMAL(20, 6),
    c_float        FLOAT,
    c_double       DOUBLE,
    c_bit          BIT(8),
    c_bool         BOOLEAN,
    c_char         CHAR(5),
    c_varchar      VARCHAR(50),
    c_tinytext     TINYTEXT,
    c_text         TEXT,
    c_mediumtext   MEDIUMTEXT,
    c_longtext     LONGTEXT,
    c_binary       BINARY(4),
    c_varbinary    VARBINARY(16),
    c_blob         BLOB,
    c_date         DATE,
    c_time         TIME,
    c_datetime     DATETIME(6),
    c_timestamp    TIMESTAMP NULL,
    c_year         YEAR,
    c_enum         ENUM('sad', 'ok', 'happy'),
    c_set          SET('a', 'b', 'c'),
    c_json         JSON,
    c_point        POINT
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4;
INSERT INTO all_types VALUES
    (1, 12, 1234, 123456, 123456789, 1234567890123, 18446744073709551615, 12345.678900, 1.5, 2.718281828459045,
     b'10101010', TRUE, 'abc', 'varchar value', 'tiny text', 'text value', 'medium text', 'long text',
     x'DEADBEEF', x'0102', x'00FF00FF',
     '2026-12-22', '13:45:30', '2026-12-22 13:45:30.123456', '2026-12-22 13:45:30', 2026,
     'happy', 'a,c', '{"a": 1, "b": [1, 2]}', ST_GeomFromText('POINT(1.5 2.5)')),
    (2, -128, -32768, -8388608, -2147483648, -9223372036854775808, 0, -0.000001, -1.5, 0,
     b'00000000', FALSE, '', '', '', '', '', '',
     x'00000000', x'', x'',
     '1000-01-01', '-838:59:59', '9999-12-31 23:59:59.999999', '1970-01-02 00:00:00', 1901,
     'sad', '', '[]', ST_GeomFromText('POINT(0 0)')),
    (3, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL,
     NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL);

CREATE TABLE empty_table (
    id    INT AUTO_INCREMENT PRIMARY KEY,
    name  VARCHAR(255) NOT NULL,
    note  VARCHAR(255) DEFAULT 'default note'
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4;

-- No primary key and two identical rows: editing must cope with this.
CREATE TABLE no_primary_key (
    label   VARCHAR(50),
    amount  INT
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4;
INSERT INTO no_primary_key VALUES ('same', 1), ('same', 1), ('other', 2), (NULL, NULL);

-- Names that need quoting everywhere.
CREATE TABLE `Weird Table` (
    `Id`                 INT PRIMARY KEY,
    `Column With Space`  VARCHAR(50),
    `select`             VARCHAR(50),
    `back``tick`         VARCHAR(50)
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4;
INSERT INTO `Weird Table` VALUES (1, 'spaces', 'reserved word', 'backtick'), (2, NULL, NULL, NULL);

-- big_table: one million rows, to test paging and speed.
CREATE TABLE big_table (
    id          INT PRIMARY KEY,
    group_id    INT NOT NULL,
    amount      DECIMAL(12, 2) NOT NULL,
    label       VARCHAR(40) NOT NULL,
    created_at  DATETIME NOT NULL,
    KEY big_table_group_id_idx (group_id)
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4;
INSERT INTO big_table
SELECT n, n % 1000, n * 1.5, CONCAT('row ', n), TIMESTAMPADD(SECOND, n, '2026-01-01 00:00:00')
FROM (SELECT 1 + a.d + b.d * 10 + c.d * 100 + e.d * 1000 + f.d * 10000 + g.d * 100000 AS n
      FROM digits a, digits b, digits c, digits e, digits f, digits g) numbers;

CREATE VIEW active_customers AS
    SELECT id, name, email, country FROM customers WHERE is_active = 1;

DELIMITER //
CREATE FUNCTION customer_order_count(wanted_customer INT) RETURNS BIGINT
    DETERMINISTIC READS SQL DATA
BEGIN
    RETURN (SELECT COUNT(*) FROM orders WHERE customer_id = wanted_customer);
END //
CREATE PROCEDURE orders_for_customer(IN wanted_customer INT)
    READS SQL DATA
BEGIN
    SELECT id, status, total, placed_at FROM orders WHERE customer_id = wanted_customer ORDER BY id;
END //
CREATE TRIGGER customers_trim_email BEFORE INSERT ON customers
    FOR EACH ROW
BEGIN
    SET NEW.email = TRIM(NEW.email);
END //
DELIMITER ;

-- A second database, to test switching databases.
CREATE DATABASE IF NOT EXISTS tableglass_other CHARACTER SET utf8mb4;
GRANT ALL PRIVILEGES ON tableglass_other.* TO 'tableglass'@'%';
DROP TABLE IF EXISTS tableglass_other.notes;
CREATE TABLE tableglass_other.notes (id INT AUTO_INCREMENT PRIMARY KEY, body TEXT NOT NULL);
INSERT INTO tableglass_other.notes (body) VALUES ('This table lives in the second database.');
