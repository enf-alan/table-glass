//! The database engines TableGlass can connect to.

/// A database engine.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum Engine {
    Postgres,
    Mysql,
    Mariadb,
    Sqlite,
    Redis,
    Valkey,
    Mongodb,
}

/// What the app needs to know about an engine before it connects.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EngineInfo {
    pub engine: Engine,
    /// The name shown to the user.
    pub name: String,
    /// The port a new connection starts with. `None` for a file database.
    pub default_port: Option<u16>,
    /// `true` when the database is a file on disk, not a server.
    pub is_file: bool,
}

impl Engine {
    pub const ALL: [Engine; 7] = [
        Engine::Postgres,
        Engine::Mysql,
        Engine::Mariadb,
        Engine::Sqlite,
        Engine::Redis,
        Engine::Valkey,
        Engine::Mongodb,
    ];

    pub fn info(self) -> EngineInfo {
        let (name, default_port) = match self {
            Engine::Postgres => ("PostgreSQL", Some(5432)),
            Engine::Mysql => ("MySQL", Some(3306)),
            Engine::Mariadb => ("MariaDB", Some(3306)),
            Engine::Sqlite => ("SQLite", None),
            Engine::Redis => ("Redis", Some(6379)),
            Engine::Valkey => ("Valkey", Some(6379)),
            Engine::Mongodb => ("MongoDB", Some(27017)),
        };
        EngineInfo {
            engine: self,
            name: name.to_string(),
            default_port,
            is_file: default_port.is_none(),
        }
    }
}

/// Every engine, in the order the app lists them.
#[uniffi::export]
pub fn supported_engines() -> Vec<EngineInfo> {
    Engine::ALL.iter().map(|e| e.info()).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lists_every_engine_once() {
        let engines = supported_engines();
        assert_eq!(engines.len(), Engine::ALL.len());
        let mut names: Vec<&str> = engines.iter().map(|e| e.name.as_str()).collect();
        names.sort_unstable();
        names.dedup();
        assert_eq!(names.len(), engines.len());
    }

    #[test]
    fn only_sqlite_is_a_file() {
        for info in supported_engines() {
            assert_eq!(info.is_file, info.engine == Engine::Sqlite, "{}", info.name);
            assert_eq!(info.default_port.is_none(), info.is_file, "{}", info.name);
        }
    }
}
