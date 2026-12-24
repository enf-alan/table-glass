//! Text that a server sends in another encoding than UTF-8, for "View Using Encoding".

use std::sync::RwLock;

use encoding_rs::Encoding;

use crate::error::{CoreError, Result};

#[derive(Clone, Copy)]
enum Kind {
    Utf8,
    Utf32,
    Other(&'static Encoding),
}

/// The encoding the bytes of a text are read in. UTF-8 until another one is chosen.
#[derive(Default)]
pub(crate) struct TextEncoding(RwLock<Option<Kind>>);

impl TextEncoding {
    /// `None` goes back to what the server converts to by itself.
    pub fn choose(&self, name: Option<&str>) -> Result<()> {
        let kind = match name {
            None => None,
            Some(name) => Some(kind(name).ok_or_else(|| {
                CoreError::not_supported(format!("Text in the encoding {name} cannot be read."))
            })?),
        };
        *self.0.write().unwrap_or_else(|e| e.into_inner()) = kind;
        Ok(())
    }

    /// Bytes that do not fit the encoding show as "�".
    pub fn read(&self, bytes: &[u8]) -> String {
        match *self.0.read().unwrap_or_else(|e| e.into_inner()) {
            None | Some(Kind::Utf8) => String::from_utf8_lossy(bytes).into_owned(),
            Some(Kind::Utf32) => bytes
                .chunks(4)
                .map(|c| {
                    <[u8; 4]>::try_from(c)
                        .ok()
                        .and_then(|c| char::from_u32(u32::from_be_bytes(c)))
                        .unwrap_or('\u{FFFD}')
                })
                .collect(),
            Some(Kind::Other(encoding)) => {
                encoding.decode_without_bom_handling(bytes).0.into_owned()
            }
        }
    }
}

/// The names MySQL and PostgreSQL use. EUC_TW is missing: no library here reads it.
fn kind(name: &str) -> Option<Kind> {
    use encoding_rs::*;
    Some(Kind::Other(match name.to_ascii_lowercase().as_str() {
        "utf8" | "utf8mb3" | "utf8mb4" => return Some(Kind::Utf8),
        "utf32" => return Some(Kind::Utf32),
        "utf16" | "ucs2" => UTF_16BE,
        "utf16le" => UTF_16LE,
        "macroma" | "macroman" => MACINTOSH,
        "latin1" | "ascii" | "win1252" => WINDOWS_1252,
        "latin2" | "iso_8859_2" => ISO_8859_2,
        "cp1250" | "win1250" => WINDOWS_1250,
        // Turkish: the same bytes as ISO 8859-9, with the free places filled.
        "latin5" | "win1254" => WINDOWS_1254,
        "hebrew" | "iso_8859_8" => ISO_8859_8,
        "greek" | "iso_8859_7" => ISO_8859_7,
        "cp1256" | "win1256" => WINDOWS_1256,
        "cp1257" | "win1257" => WINDOWS_1257,
        "cp1253" | "win1253" => WINDOWS_1253,
        "cp1251" | "win1251" => WINDOWS_1251,
        "ujis" | "euc_jp" | "euc_jis_2004" => EUC_JP,
        "sjis" => SHIFT_JIS,
        "euckr" | "euc_kr" => EUC_KR,
        "big5" => BIG5,
        "euc_cn" => GBK,
        "iso_8859_6" => ISO_8859_6,
        "iso_8859_5" => ISO_8859_5,
        "koi8u" => KOI8_U,
        "koi8r" => KOI8_R,
        "latin9" => ISO_8859_15,
        "latin8" => ISO_8859_14,
        "latin7" => ISO_8859_13,
        "latin6" => ISO_8859_10,
        "latin4" => ISO_8859_4,
        "latin3" => ISO_8859_3,
        "latin10" => ISO_8859_16,
        "win866" => IBM866,
        "win1258" => WINDOWS_1258,
        "win1255" => WINDOWS_1255,
        _ => return None,
    }))
}

/// Whether text in an encoding, by the name MySQL or PostgreSQL gives it, can be shown.
#[uniffi::export]
pub fn can_read_encoding(name: String) -> bool {
    kind(&name).is_some()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_what_was_chosen() {
        let text = TextEncoding::default();
        assert_eq!(text.read("Zoë".as_bytes()), "Zoë");
        assert_eq!(text.read(b"Zo\xEB"), "Zo\u{FFFD}");
        text.choose(Some("latin1")).unwrap();
        assert_eq!(text.read(b"Zo\xEB"), "Zoë");
        text.choose(Some("WIN1251")).unwrap();
        assert_eq!(text.read(b"\xCC\xE8\xF0"), "Мир");
        text.choose(Some("utf32")).unwrap();
        assert_eq!(text.read(b"\0\0\0Z\0\0\x5C\x71\0"), "Z山\u{FFFD}");
        text.choose(Some("utf16")).unwrap();
        assert_eq!(text.read(b"\0Z\x5C\x71"), "Z山");
        text.choose(None).unwrap();
        assert_eq!(text.read(b"Z"), "Z");
        assert!(text.choose(Some("EUC_TW")).is_err());
        assert!(!can_read_encoding("EUC_TW".into()));
    }
}
