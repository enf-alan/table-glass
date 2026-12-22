import Foundation
import Testing
@testable import TableGlassKit

@Suite("SQL editor: Beautify and Uglify")
struct SQLFormatterTests {
    @Test("A select is laid out clause by clause")
    func select() throws {
        let sql = "select o.id, c.name, count(*) as n from orders o left join customers c on c.id = o.customer_id where o.total > 100 and o.status in ('paid', 'shipped') or o.total between 1 and 5 group by o.id, c.name order by n desc limit 20;"
        #expect(try SQLFormatter.beautify(sql) == """
        SELECT
          o.id,
          c.name,
          count(*) AS n
        FROM
          orders o
          LEFT JOIN customers c ON c.id = o.customer_id
        WHERE
          o.total > 100
          AND o.status IN ('paid', 'shipped')
          OR o.total BETWEEN 1 AND 5
        GROUP BY
          o.id,
          c.name
        ORDER BY
          n DESC
        LIMIT
          20;
        """)
    }

    @Test("Formatting twice changes nothing more")
    func stable() throws {
        let sql = "select distinct a, b from t where a = -1 and b <> 'x;y' union all select 1, 2"
        let once = try SQLFormatter.beautify(sql)
        #expect(once == """
        SELECT DISTINCT
          a,
          b
        FROM
          t
        WHERE
          a = -1
          AND b <> 'x;y'
        UNION ALL
        SELECT
          1,
          2
        """)
        #expect(try SQLFormatter.beautify(once) == once)
    }

    @Test("A query in brackets is an indented block; function brackets stay on the line")
    func subquery() throws {
        #expect(try SQLFormatter.beautify("select * from (select id from t where x in (select y from u)) s where coalesce(a, 0) = 1") == """
        SELECT
          *
        FROM
          (
            SELECT
              id
            FROM
              t
            WHERE
              x IN (
                SELECT
                  y
                FROM
                  u
              )
          ) s
        WHERE
          coalesce(a, 0) = 1
        """)
    }

    @Test("Insert, update, delete and several statements")
    func changes() throws {
        #expect(try SQLFormatter.beautify("insert into t (a, b) values (1, 'x'), (2, 'y'); update t set a = 1, b = 2 where id = 3; delete from t where id = 4") == """
        INSERT INTO
          t (a, b)
        VALUES
          (1, 'x'),
          (2, 'y');

        UPDATE
          t
        SET
          a = 1,
          b = 2
        WHERE
          id = 3;

        DELETE FROM
          t
        WHERE
          id = 4
        """)
    }

    @Test("Create table puts one column on a line; types keep their brackets")
    func createTable() throws {
        #expect(try SQLFormatter.beautify("create table t (id int primary key, name varchar(20) not null default 'x', price numeric(10,2))") == """
        CREATE TABLE t (
          id int PRIMARY KEY,
          name varchar(20) NOT NULL DEFAULT 'x',
          price numeric(10, 2)
        )
        """)
    }

    @Test("Names keep their case, casts, parameters and comments stay as written")
    func details() throws {
        #expect(try SQLFormatter.beautify("select Key, \"Order\", t.*, a::text, $1, :name, data->>'k' from MyTable t -- why\nwhere a=1 /* b */ and b = @v") == """
        SELECT
          Key,
          "Order",
          t.*,
          a::text,
          $1,
          :name,
          data ->> 'k'
        FROM
          MyTable t -- why
        WHERE
          a = 1 /* b */
          AND b = @v
        """)
        #expect(try SQLFormatter.beautify("select a from t", uppercaseKeywords: false) == "select\n  a\nfrom\n  t")
    }

    @Test("Text that cannot be formatted says why")
    func failures() {
        #expect(throws: SQLFormatter.Failure(message: "This text cannot be formatted: a bracket is not closed.")) { try SQLFormatter.beautify("select (1") }
        #expect(throws: SQLFormatter.Failure(message: "This text cannot be formatted: there is a \")\" too many.")) { try SQLFormatter.beautify("select 1)") }
        #expect(throws: SQLFormatter.Failure(message: "This text cannot be formatted: a quote is not closed.")) { try SQLFormatter.beautify("select 'abc") }
        #expect(throws: SQLFormatter.Failure(message: "This text cannot be formatted: a comment is not closed.")) { try SQLFormatter.uglify("select 1 /* x") }
    }

    @Test("Uglify puts everything on one line with no needless spaces")
    func uglify() throws {
        let sql = """
        SELECT
          a,
          count(*) AS n -- how many
        FROM
          t
        WHERE
          a = 'x  y'
          AND b >= 2;
        select 2
        """
        let small = try SQLFormatter.uglify(sql)
        #expect(small == "SELECT a,count(*)AS n /* how many */ FROM t WHERE a='x  y' AND b>=2;select 2")
        // The same statements come back when it is laid out again.
        #expect(try SQLFormatter.beautify(small).hasPrefix("SELECT\n  a,\n  count(*) AS n /* how many */\nFROM\n  t\nWHERE\n  a = 'x  y'\n  AND b >= 2;\n\nSELECT\n  2"))
    }
}
