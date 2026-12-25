//! Sequences and user defined types of PostgreSQL: reading them, writing out
//! their CREATE statements and turning edits into statements.

use crate::error::{CoreError, Result};
use crate::sqlgen::{Dialect, quote_ident, quote_table};
use crate::structure::quote_text;
use crate::types::{TableRef, Value};

const PG: Dialect = Dialect::Postgres;

/// A sequence, as its tab shows it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SequenceInfo {
    pub name: String,
    pub owner: String,
    pub comment: Option<String>,
    /// `smallint`, `integer` or `bigint`.
    pub data_type: String,
    /// The value given out last; `None` while none was, or when the user may not read it.
    pub current: Option<i64>,
    pub min: i64,
    pub max: i64,
    pub start: i64,
    pub increment: i64,
    pub cache: i64,
    pub cycles: bool,
    /// The columns that take their values from it, as "table.column".
    pub used_by: Vec<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum TypeKind {
    Enumeration,
    Composite,
    Domain,
    Range,
}

/// A value of an enumeration, an attribute of a composite type or a check of a domain.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TypeEntry {
    pub name: String,
    /// The type of an attribute, or the text of a check such as `CHECK (VALUE > 0)`; empty for a value.
    pub detail: String,
    /// The name it has in the database; `None` for one that is being added.
    pub original: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TypeInfo {
    pub name: String,
    pub kind: TypeKind,
    pub owner: String,
    pub comment: Option<String>,
    pub entries: Vec<TypeEntry>,
    /// The type a domain or a range is made from.
    pub base: Option<String>,
    /// For domains.
    pub default_value: Option<String>,
    pub not_null: bool,
}

fn text(row: &[Value], at: usize) -> Option<String> {
    match row.get(at) {
        Some(Value::Text { value }) => Some(value.clone()),
        Some(Value::Int { value }) => Some(value.to_string()),
        Some(Value::Bool { value }) => Some(value.to_string()),
        _ => None,
    }
}

fn owner_schema(item: &TableRef) -> String {
    match &item.schema {
        Some(schema) => quote_text(PG, schema),
        None => "current_schema()".to_string(),
    }
}

/// One row with everything about a sequence.
pub fn sequence_query(item: &TableRef) -> String {
    format!(
        "SELECT pg_get_userbyid(c.relowner)::text, obj_description(c.oid, 'pg_class'), \
                format_type(s.seqtypid, NULL), v.last_value::text, s.seqmin::text, s.seqmax::text, \
                s.seqstart::text, s.seqincrement::text, s.seqcache::text, s.seqcycle::text, \
                (SELECT string_agg(DISTINCT format('%s.%s', t.relname, a.attname), E'\\n') FROM ( \
                   SELECT d.refobjid AS rel, d.refobjsubid AS num FROM pg_depend d \
                   WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid \
                     AND d.refclassid = 'pg_class'::regclass AND d.deptype IN ('a', 'i') \
                   UNION SELECT ad.adrelid, ad.adnum FROM pg_depend d \
                   JOIN pg_attrdef ad ON ad.oid = d.objid \
                   WHERE d.classid = 'pg_attrdef'::regclass AND d.refclassid = 'pg_class'::regclass \
                     AND d.refobjid = c.oid) u \
                 JOIN pg_class t ON t.oid = u.rel \
                 JOIN pg_attribute a ON a.attrelid = u.rel AND a.attnum = u.num) \
         FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace \
         JOIN pg_sequence s ON s.seqrelid = c.oid \
         LEFT JOIN pg_sequences v ON v.schemaname = n.nspname AND v.sequencename = c.relname \
         WHERE c.relname = {} AND n.nspname = {}",
        quote_text(PG, &item.name),
        owner_schema(item)
    )
}

pub fn sequence_from(item: &TableRef, rows: &[Vec<Value>]) -> Result<SequenceInfo> {
    let row = rows
        .first()
        .ok_or_else(|| CoreError::database(format!("There is no sequence \"{}\".", item.name)))?;
    let number = |at: usize| -> Result<i64> {
        text(row, at)
            .and_then(|t| t.parse().ok())
            .ok_or_else(|| CoreError::database("The sequence could not be read."))
    };
    Ok(SequenceInfo {
        name: item.name.clone(),
        owner: text(row, 0).unwrap_or_default(),
        comment: text(row, 1),
        data_type: text(row, 2).unwrap_or_else(|| "bigint".into()),
        current: text(row, 3).and_then(|t| t.parse().ok()),
        min: number(4)?,
        max: number(5)?,
        start: number(6)?,
        increment: number(7)?,
        cache: number(8)?,
        cycles: text(row, 9).as_deref() == Some("true"),
        used_by: text(row, 10)
            .map(|t| t.lines().map(str::to_string).collect())
            .unwrap_or_default(),
    })
}

fn sequence_options(s: &SequenceInfo) -> String {
    format!(
        "INCREMENT BY {} MINVALUE {} MAXVALUE {} START WITH {} CACHE {}{}",
        s.increment,
        s.min,
        s.max,
        s.start,
        s.cache,
        if s.cycles { " CYCLE" } else { " NO CYCLE" }
    )
}

fn filled(text: &Option<String>) -> Option<&str> {
    text.as_deref().filter(|t| !t.is_empty())
}

fn comment(what: &str, name: &str, comment: &Option<String>) -> String {
    format!(
        "COMMENT ON {what} {name} IS {}",
        filled(comment).map_or("NULL".to_string(), |c| quote_text(PG, c))
    )
}

fn set_value(full: &str, value: i64) -> String {
    format!("SELECT setval({}, {value})", quote_text(PG, full))
}

/// The statements that make the sequence as it is now.
pub fn sequence_script(item: &TableRef, s: &SequenceInfo) -> Vec<String> {
    let full = quote_table(PG, item);
    let mut out = vec![format!(
        "CREATE SEQUENCE {full} AS {} {}",
        s.data_type,
        sequence_options(s)
    )];
    if let Some(value) = s.current {
        out.push(set_value(&full, value));
    }
    if filled(&s.comment).is_some() {
        out.push(comment("SEQUENCE", &full, &s.comment));
    }
    out
}

fn named(schema: &Option<String>, name: &str, what: &str) -> Result<TableRef> {
    let name = name.trim();
    if name.is_empty() {
        return Err(CoreError::invalid(format!("The {what} needs a name.")));
    }
    Ok(TableRef {
        schema: schema.clone(),
        name: name.to_string(),
    })
}

/// The statements that make a sequence (`from` is `None`) or change it.
pub fn sequence_changes(
    schema: &Option<String>,
    from: Option<&SequenceInfo>,
    to: &SequenceInfo,
) -> Result<Vec<String>> {
    let target = named(schema, &to.name, "sequence")?;
    if to.increment == 0 {
        return Err(CoreError::invalid("The increment cannot be 0."));
    }
    if to.cache < 1 {
        return Err(CoreError::invalid("The cache size has to be 1 or more."));
    }
    let Some(from) = from else {
        let mut out = sequence_script(&target, to);
        if !to.owner.trim().is_empty() {
            out.push(format!(
                "ALTER SEQUENCE {} OWNER TO {}",
                quote_table(PG, &target),
                quote_ident(PG, to.owner.trim())
            ));
        }
        return Ok(out);
    };
    let item = TableRef {
        schema: schema.clone(),
        name: from.name.clone(),
    };
    let full = quote_table(PG, &item);
    let mut out = Vec::new();
    let mut options = Vec::new();
    if to.data_type != from.data_type {
        options.push(format!("AS {}", to.data_type));
    }
    for (name, old, new) in [
        ("INCREMENT BY", from.increment, to.increment),
        ("MINVALUE", from.min, to.min),
        ("MAXVALUE", from.max, to.max),
        ("START WITH", from.start, to.start),
        ("CACHE", from.cache, to.cache),
    ] {
        if old != new {
            options.push(format!("{name} {new}"));
        }
    }
    if from.cycles != to.cycles {
        options.push(if to.cycles { "CYCLE" } else { "NO CYCLE" }.to_string());
    }
    // A new value that only fits the new limits needs them first, and the other way round:
    // RESTART belongs to the same statement, so the server looks at both together.
    if from.current != to.current && !options.is_empty() {
        options.push(format!("RESTART WITH {}", to.current.unwrap_or(to.start)));
    }
    if !options.is_empty() {
        out.push(format!("ALTER SEQUENCE {full} {}", options.join(" ")));
    }
    if from.current != to.current {
        match to.current {
            Some(value) => out.push(set_value(&full, value)),
            None if options.is_empty() => out.push(format!("ALTER SEQUENCE {full} RESTART")),
            None => {}
        }
    }
    if from.owner != to.owner.trim() && !to.owner.trim().is_empty() {
        out.push(format!(
            "ALTER SEQUENCE {full} OWNER TO {}",
            quote_ident(PG, to.owner.trim())
        ));
    }
    if filled(&from.comment) != filled(&to.comment) {
        out.push(comment("SEQUENCE", &full, &to.comment));
    }
    if target.name != from.name {
        out.push(format!(
            "ALTER SEQUENCE {full} RENAME TO {}",
            quote_ident(PG, &target.name)
        ));
    }
    Ok(out)
}

/// First the row of the type, then one row for each of its entries.
pub fn type_query(item: &TableRef) -> String {
    format!(
        "WITH t AS (SELECT t.* FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace \
                    WHERE t.typname = {} AND n.nspname = {}) \
         SELECT kind, a, b, c, d, e FROM ( \
           SELECT 0 AS step, 0::float8 AS place, t.typtype::text AS kind, \
                  pg_get_userbyid(t.typowner)::text AS a, obj_description(t.oid, 'pg_type') AS b, \
                  CASE t.typtype WHEN 'd' THEN format_type(t.typbasetype, t.typtypmod) \
                       WHEN 'r' THEN (SELECT format_type(r.rngsubtype, NULL) FROM pg_range r WHERE r.rngtypid = t.oid) END AS c, \
                  t.typdefault AS d, t.typnotnull::text AS e FROM t \
           UNION ALL SELECT 1, v.enumsortorder, 'v', v.enumlabel::text, '', NULL, NULL, NULL \
             FROM t JOIN pg_enum v ON v.enumtypid = t.oid \
           UNION ALL SELECT 1, a.attnum, 'v', a.attname::text, format_type(a.atttypid, a.atttypmod), NULL, NULL, NULL \
             FROM t JOIN pg_attribute a ON a.attrelid = t.typrelid \
             WHERE t.typtype = 'c' AND a.attnum > 0 AND NOT a.attisdropped \
           UNION ALL SELECT 1, 0, 'v', k.conname::text, pg_get_constraintdef(k.oid), NULL, NULL, NULL \
             FROM t JOIN pg_constraint k ON k.contypid = t.oid WHERE k.contype = 'c' \
         ) x ORDER BY step, place, a",
        quote_text(PG, &item.name),
        owner_schema(item)
    )
}

pub fn type_from(item: &TableRef, rows: &[Vec<Value>]) -> Result<TypeInfo> {
    let row = rows
        .first()
        .ok_or_else(|| CoreError::database(format!("There is no type \"{}\".", item.name)))?;
    let kind = match text(row, 0).as_deref() {
        Some("e") => TypeKind::Enumeration,
        Some("d") => TypeKind::Domain,
        Some("r") => TypeKind::Range,
        _ => TypeKind::Composite,
    };
    Ok(TypeInfo {
        name: item.name.clone(),
        kind,
        owner: text(row, 1).unwrap_or_default(),
        comment: text(row, 2),
        base: text(row, 3),
        default_value: text(row, 4),
        not_null: text(row, 5).as_deref() == Some("true"),
        entries: rows[1..]
            .iter()
            .map(|entry| {
                let name = text(entry, 1).unwrap_or_default();
                TypeEntry {
                    original: Some(name.clone()),
                    name,
                    detail: text(entry, 2).unwrap_or_default(),
                }
            })
            .collect(),
    })
}

fn check_entries(t: &TypeInfo) -> Result<()> {
    for entry in &t.entries {
        // The empty text is a value an enumeration can have; the rest needs a name.
        if t.kind != TypeKind::Enumeration
            && (entry.name.trim().is_empty() || entry.detail.trim().is_empty())
        {
            return Err(CoreError::invalid(match t.kind {
                TypeKind::Composite => "Every attribute needs a name and a type.",
                _ => "Every check needs a name and a condition.",
            }));
        }
    }
    Ok(())
}

/// A condition may be typed bare or as `CHECK (...)`.
fn check_text(detail: &str) -> String {
    let detail = detail.trim();
    if detail
        .get(..5)
        .is_some_and(|w| w.eq_ignore_ascii_case("check"))
        && detail[5..].trim_start().starts_with('(')
    {
        detail.to_string()
    } else {
        format!("CHECK ({detail})")
    }
}

/// The statements that make the type as it is now.
pub fn type_script(item: &TableRef, t: &TypeInfo) -> Result<Vec<String>> {
    check_entries(t)?;
    let full = quote_table(PG, item);
    let base = || {
        filled(&t.base)
            .map(str::trim)
            .ok_or_else(|| CoreError::invalid("Write the type it is made from."))
    };
    let mut out = vec![match t.kind {
        TypeKind::Enumeration => format!(
            "CREATE TYPE {full} AS ENUM ({})",
            t.entries
                .iter()
                .map(|e| quote_text(PG, &e.name))
                .collect::<Vec<_>>()
                .join(", ")
        ),
        TypeKind::Composite => format!(
            "CREATE TYPE {full} AS ({})",
            t.entries
                .iter()
                .map(|e| format!("{} {}", quote_ident(PG, e.name.trim()), e.detail.trim()))
                .collect::<Vec<_>>()
                .join(", ")
        ),
        TypeKind::Range => format!("CREATE TYPE {full} AS RANGE (subtype = {})", base()?),
        TypeKind::Domain => {
            let mut text = format!("CREATE DOMAIN {full} AS {}", base()?);
            if let Some(value) = filled(&t.default_value) {
                text += &format!(" DEFAULT {value}");
            }
            if t.not_null {
                text += " NOT NULL";
            }
            for entry in &t.entries {
                text += &format!(
                    " CONSTRAINT {} {}",
                    quote_ident(PG, entry.name.trim()),
                    check_text(&entry.detail)
                );
            }
            text
        }
    }];
    if filled(&t.comment).is_some() {
        out.push(comment("TYPE", &full, &t.comment));
    }
    Ok(out)
}

/// The statements that make a type (`from` is `None`) or change it.
pub fn type_changes(
    schema: &Option<String>,
    from: Option<&TypeInfo>,
    to: &TypeInfo,
) -> Result<Vec<String>> {
    let target = named(schema, &to.name, "type")?;
    let new_owner = to.owner.trim();
    let Some(from) = from else {
        let mut out = type_script(&target, to)?;
        if !new_owner.is_empty() {
            out.push(format!(
                "ALTER TYPE {} OWNER TO {}",
                quote_table(PG, &target),
                quote_ident(PG, new_owner)
            ));
        }
        return Ok(out);
    };
    check_entries(to)?;
    let full = quote_table(
        PG,
        &TableRef {
            schema: schema.clone(),
            name: from.name.clone(),
        },
    );
    let mut out = Vec::new();
    let old = |entry: &TypeEntry| {
        from.entries
            .iter()
            .find(|e| e.original.is_some() && e.original == entry.original)
    };
    // What is dropped goes first, so that its name is free for a new one.
    for gone in from
        .entries
        .iter()
        .filter(|e| !to.entries.iter().any(|n| n.original == e.original))
    {
        let name = quote_ident(PG, &gone.name);
        match from.kind {
            TypeKind::Composite => out.push(format!("ALTER TYPE {full} DROP ATTRIBUTE {name}")),
            TypeKind::Domain => out.push(format!("ALTER DOMAIN {full} DROP CONSTRAINT {name}")),
            _ => {
                return Err(CoreError::invalid(format!(
                    "PostgreSQL cannot remove the value \"{}\" from an enumeration. Make a new type without it and change the columns to that type.",
                    gone.name
                )));
            }
        }
    }
    for entry in &to.entries {
        let name = quote_ident(PG, entry.name.trim());
        let detail = entry.detail.trim();
        match (from.kind, old(entry)) {
            (TypeKind::Enumeration, None) => out.push(format!(
                "ALTER TYPE {full} ADD VALUE {}",
                quote_text(PG, &entry.name)
            )),
            (TypeKind::Enumeration, Some(was)) => {
                if was.name != entry.name {
                    out.push(format!(
                        "ALTER TYPE {full} RENAME VALUE {} TO {}",
                        quote_text(PG, &was.name),
                        quote_text(PG, &entry.name)
                    ));
                }
            }
            (TypeKind::Composite, None) => {
                out.push(format!("ALTER TYPE {full} ADD ATTRIBUTE {name} {detail}"));
            }
            (TypeKind::Composite, Some(was)) => {
                if was.name != entry.name.trim() {
                    out.push(format!(
                        "ALTER TYPE {full} RENAME ATTRIBUTE {} TO {name}",
                        quote_ident(PG, &was.name)
                    ));
                }
                if was.detail != detail {
                    out.push(format!(
                        "ALTER TYPE {full} ALTER ATTRIBUTE {name} TYPE {detail}"
                    ));
                }
            }
            (TypeKind::Domain, None) => out.push(format!(
                "ALTER DOMAIN {full} ADD CONSTRAINT {name} {}",
                check_text(detail)
            )),
            (TypeKind::Domain, Some(was)) => {
                if was.detail != detail {
                    out.push(format!(
                        "ALTER DOMAIN {full} DROP CONSTRAINT {}",
                        quote_ident(PG, &was.name)
                    ));
                    out.push(format!(
                        "ALTER DOMAIN {full} ADD CONSTRAINT {name} {}",
                        check_text(detail)
                    ));
                } else if was.name != entry.name.trim() {
                    out.push(format!(
                        "ALTER DOMAIN {full} RENAME CONSTRAINT {} TO {name}",
                        quote_ident(PG, &was.name)
                    ));
                }
            }
            (TypeKind::Range, _) => {}
        }
    }
    if from.kind == TypeKind::Domain {
        if filled(&from.default_value) != filled(&to.default_value) {
            out.push(match filled(&to.default_value) {
                Some(value) => format!("ALTER DOMAIN {full} SET DEFAULT {value}"),
                None => format!("ALTER DOMAIN {full} DROP DEFAULT"),
            });
        }
        if from.not_null != to.not_null {
            out.push(format!(
                "ALTER DOMAIN {full} {} NOT NULL",
                if to.not_null { "SET" } else { "DROP" }
            ));
        }
    }
    if from.owner != new_owner && !new_owner.is_empty() {
        out.push(format!(
            "ALTER TYPE {full} OWNER TO {}",
            quote_ident(PG, new_owner)
        ));
    }
    if filled(&from.comment) != filled(&to.comment) {
        out.push(comment("TYPE", &full, &to.comment));
    }
    if target.name != from.name {
        out.push(format!(
            "ALTER TYPE {full} RENAME TO {}",
            quote_ident(PG, &target.name)
        ));
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sequence() -> SequenceInfo {
        SequenceInfo {
            name: "s".into(),
            owner: "me".into(),
            comment: None,
            data_type: "bigint".into(),
            current: Some(5),
            min: 1,
            max: 100,
            start: 1,
            increment: 1,
            cache: 1,
            cycles: false,
            used_by: vec![],
        }
    }

    fn entry(name: &str, detail: &str, original: Option<&str>) -> TypeEntry {
        TypeEntry {
            name: name.into(),
            detail: detail.into(),
            original: original.map(Into::into),
        }
    }

    fn typed(kind: TypeKind, entries: Vec<TypeEntry>) -> TypeInfo {
        TypeInfo {
            name: "t".into(),
            kind,
            owner: "me".into(),
            comment: None,
            entries,
            base: None,
            default_value: None,
            not_null: false,
        }
    }

    #[test]
    fn changing_a_sequence() {
        let schema = Some("p".to_string());
        let from = sequence();
        assert!(
            sequence_changes(&schema, Some(&from), &from)
                .unwrap()
                .is_empty()
        );
        let mut to = from.clone();
        to.current = Some(9);
        assert_eq!(
            sequence_changes(&schema, Some(&from), &to).unwrap(),
            vec!["SELECT setval('\"p\".\"s\"', 9)"]
        );
        to.max = 9;
        to.comment = Some("it's".into());
        to.name = "z".into();
        assert_eq!(
            sequence_changes(&schema, Some(&from), &to).unwrap(),
            vec![
                "ALTER SEQUENCE \"p\".\"s\" MAXVALUE 9 RESTART WITH 9",
                "SELECT setval('\"p\".\"s\"', 9)",
                "COMMENT ON SEQUENCE \"p\".\"s\" IS 'it''s'",
                "ALTER SEQUENCE \"p\".\"s\" RENAME TO \"z\"",
            ]
        );
        to.increment = 0;
        assert!(sequence_changes(&schema, Some(&from), &to).is_err());
    }

    #[test]
    fn changing_types() {
        let from = typed(
            TypeKind::Enumeration,
            vec![entry("a", "", Some("a")), entry("b", "", Some("b"))],
        );
        let mut to = from.clone();
        to.entries[1].name = "bee".into();
        to.entries.push(entry("c", "", None));
        assert_eq!(
            type_changes(&None, Some(&from), &to).unwrap(),
            vec![
                "ALTER TYPE \"t\" RENAME VALUE 'b' TO 'bee'",
                "ALTER TYPE \"t\" ADD VALUE 'c'"
            ]
        );
        to.entries.remove(0);
        assert!(type_changes(&None, Some(&from), &to).is_err());

        let from = typed(
            TypeKind::Composite,
            vec![
                entry("x", "integer", Some("x")),
                entry("y", "text", Some("y")),
            ],
        );
        let to = typed(
            TypeKind::Composite,
            vec![
                entry("yy", "varchar(9)", Some("y")),
                entry("x", "date", None),
            ],
        );
        assert_eq!(
            type_changes(&None, Some(&from), &to).unwrap(),
            vec![
                "ALTER TYPE \"t\" DROP ATTRIBUTE \"x\"",
                "ALTER TYPE \"t\" RENAME ATTRIBUTE \"y\" TO \"yy\"",
                "ALTER TYPE \"t\" ALTER ATTRIBUTE \"yy\" TYPE varchar(9)",
                "ALTER TYPE \"t\" ADD ATTRIBUTE \"x\" date",
            ]
        );

        let mut domain = typed(TypeKind::Domain, vec![entry("ok", "VALUE > 0", None)]);
        assert!(type_changes(&None, None, &domain).is_err());
        domain.base = Some("integer".into());
        domain.not_null = true;
        domain.owner = String::new();
        assert_eq!(
            type_changes(&None, None, &domain).unwrap(),
            vec!["CREATE DOMAIN \"t\" AS integer NOT NULL CONSTRAINT \"ok\" CHECK (VALUE > 0)"]
        );
    }
}
