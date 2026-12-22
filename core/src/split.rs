//! Splits a piece of PostgreSQL text into its statements.
//!
//! PostgreSQL runs everything sent in one message as a single transaction and
//! gives one answer, so to give each statement its own result (as psql does)
//! the text is split here first. MySQL and SQLite split on their own.

/// The statements of `sql`, without their closing semicolons. Statements that
/// hold nothing but white space and comments are left out.
pub fn split_statements(sql: &str) -> Vec<String> {
    let chars: Vec<char> = sql.chars().collect();
    let mut statements = Vec::new();
    let mut current = String::new();
    // `true` once the statement has something other than space and comments.
    let mut has_content = false;
    // Words seen so far in the statement, upper case, to follow BEGIN … END
    // inside CREATE FUNCTION / PROCEDURE bodies written in plain SQL.
    let mut words: Vec<String> = Vec::new();
    let mut body_depth = 0usize;
    let mut i = 0;

    while i < chars.len() {
        let c = chars[i];
        let next = chars.get(i + 1).copied();
        match c {
            '-' if next == Some('-') => {
                while i < chars.len() && chars[i] != '\n' {
                    current.push(chars[i]);
                    i += 1;
                }
            }
            '/' if next == Some('*') => {
                let mut depth = 0;
                while i < chars.len() {
                    if chars[i] == '/' && chars.get(i + 1) == Some(&'*') {
                        depth += 1;
                        current.push_str("/*");
                        i += 2;
                    } else if chars[i] == '*' && chars.get(i + 1) == Some(&'/') {
                        depth -= 1;
                        current.push_str("*/");
                        i += 2;
                        if depth == 0 {
                            break;
                        }
                    } else {
                        current.push(chars[i]);
                        i += 1;
                    }
                }
            }
            '\'' => {
                // E'…' strings also take backslash escapes.
                let escapes = i > 0
                    && matches!(chars[i - 1], 'e' | 'E')
                    && (i < 2 || !is_word_char(chars[i - 2]));
                has_content = true;
                current.push(c);
                i += 1;
                while i < chars.len() {
                    let d = chars[i];
                    current.push(d);
                    i += 1;
                    if d == '\\' && escapes && i < chars.len() {
                        current.push(chars[i]);
                        i += 1;
                    } else if d == '\'' {
                        if chars.get(i) == Some(&'\'') {
                            current.push('\'');
                            i += 1;
                        } else {
                            break;
                        }
                    }
                }
            }
            '"' => {
                has_content = true;
                current.push(c);
                i += 1;
                while i < chars.len() {
                    let d = chars[i];
                    current.push(d);
                    i += 1;
                    if d == '"' {
                        if chars.get(i) == Some(&'"') {
                            current.push('"');
                            i += 1;
                        } else {
                            break;
                        }
                    }
                }
            }
            '$' if dollar_tag(&chars, i).is_some() && (i == 0 || !is_word_char(chars[i - 1])) => {
                let tag = dollar_tag(&chars, i).unwrap_or_default();
                has_content = true;
                current.extend(tag.iter());
                i += tag.len();
                loop {
                    if i >= chars.len() {
                        break;
                    }
                    if chars[i] == '$' && chars[i..].starts_with(&tag) {
                        current.extend(tag.iter());
                        i += tag.len();
                        break;
                    }
                    current.push(chars[i]);
                    i += 1;
                }
            }
            ';' if body_depth == 0 => {
                if has_content {
                    statements.push(current.trim().to_string());
                }
                current.clear();
                has_content = false;
                words.clear();
                i += 1;
            }
            c if is_word_start(c) => {
                let start = i;
                while i < chars.len() && is_word_char(chars[i]) {
                    i += 1;
                }
                let word: String = chars[start..i].iter().collect();
                current.push_str(&word);
                has_content = true;
                let upper = word.to_ascii_uppercase();
                if creates_routine(&words) {
                    match upper.as_str() {
                        "ATOMIC" if words.last().map(String::as_str) == Some("BEGIN") => {
                            body_depth = 1;
                        }
                        "CASE" if body_depth > 0 => body_depth += 1,
                        "END" if body_depth > 0 => body_depth -= 1,
                        _ => {}
                    }
                }
                if words.len() < 8 || upper == "BEGIN" {
                    words.push(upper);
                } else if let Some(last) = words.last_mut() {
                    *last = upper;
                }
            }
            _ => {
                if !c.is_whitespace() {
                    has_content = true;
                }
                current.push(c);
                i += 1;
            }
        }
    }
    if has_content {
        statements.push(current.trim().to_string());
    }
    statements
}

fn is_word_start(c: char) -> bool {
    c.is_alphabetic() || c == '_'
}

fn is_word_char(c: char) -> bool {
    c.is_alphanumeric() || c == '_' || c == '$'
}

/// `$$` or `$tag$` starting at `at`.
fn dollar_tag(chars: &[char], at: usize) -> Option<Vec<char>> {
    let mut end = at + 1;
    while end < chars.len() {
        let c = chars[end];
        if c == '$' {
            return Some(chars[at..=end].to_vec());
        }
        let ok = if end == at + 1 {
            is_word_start(c)
        } else {
            c.is_alphanumeric() || c == '_'
        };
        if !ok {
            return None;
        }
        end += 1;
    }
    None
}

/// `CREATE [OR REPLACE] FUNCTION|PROCEDURE …`
fn creates_routine(words: &[String]) -> bool {
    words.first().map(String::as_str) == Some("CREATE")
        && words
            .iter()
            .take(4)
            .any(|w| w == "FUNCTION" || w == "PROCEDURE")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn splits_on_semicolons() {
        assert_eq!(
            split_statements("SELECT 1; SELECT 2 ;\n\nSELECT 3"),
            vec!["SELECT 1", "SELECT 2", "SELECT 3"]
        );
        assert_eq!(split_statements(""), Vec::<String>::new());
        assert_eq!(split_statements(" ;; ; "), Vec::<String>::new());
    }

    #[test]
    fn semicolons_inside_strings_and_names_do_not_split() {
        assert_eq!(
            split_statements("SELECT 'a;b', 'it''s;', \"col;umn\"; SELECT E'x\\';y'"),
            vec!["SELECT 'a;b', 'it''s;', \"col;umn\"", "SELECT E'x\\';y'"]
        );
    }

    #[test]
    fn a_plain_string_does_not_take_backslash_escapes() {
        assert_eq!(
            split_statements("SELECT 'a\\'; SELECT 2"),
            vec!["SELECT 'a\\'", "SELECT 2"]
        );
    }

    #[test]
    fn comments_do_not_split_and_do_not_count_as_statements() {
        assert_eq!(
            split_statements("-- one; two\nSELECT 1; /* a; /* nested; */ b; */ SELECT 2; -- end"),
            vec![
                "-- one; two\nSELECT 1",
                "/* a; /* nested; */ b; */ SELECT 2"
            ]
        );
    }

    #[test]
    fn dollar_quoted_bodies_stay_whole() {
        let sql = "CREATE FUNCTION f() RETURNS int LANGUAGE plpgsql AS $body$\nBEGIN\n  RETURN 1;\nEND;\n$body$; SELECT $$a;b$$; SELECT $1";
        let parts = split_statements(sql);
        assert_eq!(parts.len(), 3);
        assert!(parts[0].ends_with("$body$"));
        assert_eq!(parts[1], "SELECT $$a;b$$");
        assert_eq!(parts[2], "SELECT $1");
    }

    #[test]
    fn sql_standard_function_bodies_stay_whole() {
        let sql = "CREATE OR REPLACE FUNCTION f(a int) RETURNS int BEGIN ATOMIC SELECT CASE WHEN a > 0 THEN 1 ELSE 2 END; SELECT 2; END; SELECT 3";
        let parts = split_statements(sql);
        assert_eq!(parts.len(), 2);
        assert!(parts[0].ends_with("END"));
        assert_eq!(parts[1], "SELECT 3");
    }

    #[test]
    fn begin_and_end_of_a_transaction_split_normally() {
        assert_eq!(
            split_statements("BEGIN; UPDATE t SET a = 1; END;"),
            vec!["BEGIN", "UPDATE t SET a = 1", "END"]
        );
    }
}
