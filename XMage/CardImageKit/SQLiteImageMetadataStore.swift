import Foundation
import SQLite3

public actor SQLiteImageMetadataStore: ImageMetadataStore, ScryfallImageCatalogWriter {
    private var database: OpaquePointer?
    private let databaseURL: URL

    public init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var handle: OpaquePointer?
        let result = sqlite3_open(databaseURL.path, &handle)
        guard result == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open database."
            if let handle { sqlite3_close(handle) }
            throw CardImageError.database(message)
        }
        database = handle
        sqlite3_busy_timeout(handle, 5_000)
        try Self.execute(handle, sql: "PRAGMA journal_mode=WAL;")
        try Self.execute(handle, sql: "PRAGMA synchronous=NORMAL;")
        try Self.execute(handle, sql: "PRAGMA foreign_keys=ON;")
        try Self.execute(handle, sql: """
            CREATE TABLE IF NOT EXISTS image_assets (
                sha256 TEXT PRIMARY KEY,
                width INTEGER NOT NULL,
                height INTEGER NOT NULL,
                format TEXT NOT NULL,
                byte_count INTEGER NOT NULL,
                relative_path TEXT NOT NULL,
                created_at REAL NOT NULL,
                last_accessed_at REAL NOT NULL
            );

            CREATE TABLE IF NOT EXISTS source_assets (
                source_id TEXT PRIMARY KEY,
                asset_sha256 TEXT NOT NULL,
                source_uri TEXT NOT NULL DEFAULT '',
                downloaded_at REAL NOT NULL,
                FOREIGN KEY(asset_sha256) REFERENCES image_assets(sha256)
                    ON DELETE CASCADE
            );

            CREATE TABLE IF NOT EXISTS offline_pins (
                source_id TEXT PRIMARY KEY,
                pinned_at REAL NOT NULL
            );

            CREATE TABLE IF NOT EXISTS scryfall_printing_index (
                set_code TEXT NOT NULL COLLATE NOCASE,
                collector_number TEXT NOT NULL COLLATE NOCASE,
                card_name TEXT NOT NULL COLLATE NOCASE,
                printing_id TEXT NOT NULL,
                PRIMARY KEY(set_code, collector_number, card_name, printing_id)
            );

            CREATE INDEX IF NOT EXISTS idx_scryfall_printing_lookup
                ON scryfall_printing_index(set_code, collector_number, card_name);

            CREATE TABLE IF NOT EXISTS scryfall_image_records (
                printing_id TEXT NOT NULL,
                face_index INTEGER NOT NULL,
                small_uri TEXT,
                normal_uri TEXT,
                large_uri TEXT,
                png_uri TEXT,
                art_crop_uri TEXT,
                border_crop_uri TEXT,
                PRIMARY KEY(printing_id, face_index)
            );

            CREATE INDEX IF NOT EXISTS idx_source_assets_asset
                ON source_assets(asset_sha256);
            CREATE INDEX IF NOT EXISTS idx_assets_last_accessed
                ON image_assets(last_accessed_at);
            """)
    }

    deinit {
        if let database { sqlite3_close(database) }
    }

    public func assetID(forSource sourceID: ImageSourceID, matchingURI: String?) throws -> ImageAssetID? {
        let statement = try prepare("SELECT asset_sha256, source_uri FROM source_assets WHERE source_id = ?1 LIMIT 1;")
        defer { sqlite3_finalize(statement) }
        try bind(sourceID.rawValue, to: statement, at: 1)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let value = sqlite3_column_text(statement, 0) else { return nil }
        if let matchingURI {
            let storedURI = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
            guard storedURI == matchingURI else { return nil }
        }
        return ImageAssetID(sha256: String(cString: value))
    }

    public func asset(for id: ImageAssetID) throws -> ImageAsset? {
        let statement = try prepare("""
            SELECT sha256, width, height, format, byte_count, relative_path, created_at
            FROM image_assets WHERE sha256 = ?1 LIMIT 1;
            """)
        defer { sqlite3_finalize(statement) }
        try bind(id.sha256, to: statement, at: 1)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return try decodeAsset(statement)
    }

    public func record(asset: ImageAsset, forSource sourceID: ImageSourceID, sourceURI: String?) throws {
        try withTransaction {
            let assetStatement = try prepare("""
                INSERT INTO image_assets(
                    sha256, width, height, format, byte_count,
                    relative_path, created_at, last_accessed_at
                ) VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
                ON CONFLICT(sha256) DO UPDATE SET
                    last_accessed_at = excluded.last_accessed_at;
                """)
            defer { sqlite3_finalize(assetStatement) }
            try bind(asset.id.sha256, to: assetStatement, at: 1)
            sqlite3_bind_int(assetStatement, 2, Int32(asset.width))
            sqlite3_bind_int(assetStatement, 3, Int32(asset.height))
            try bind(asset.format.rawValue, to: assetStatement, at: 4)
            sqlite3_bind_int64(assetStatement, 5, sqlite3_int64(asset.byteCount))
            try bind(asset.relativePath, to: assetStatement, at: 6)
            sqlite3_bind_double(assetStatement, 7, asset.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(assetStatement, 8, Date().timeIntervalSince1970)
            try stepDone(assetStatement)

            let mappingStatement = try prepare("""
                INSERT INTO source_assets(source_id, asset_sha256, source_uri, downloaded_at)
                VALUES(?1, ?2, ?3, ?4)
                ON CONFLICT(source_id) DO UPDATE SET
                    asset_sha256 = excluded.asset_sha256,
                    source_uri = excluded.source_uri,
                    downloaded_at = excluded.downloaded_at;
                """)
            defer { sqlite3_finalize(mappingStatement) }
            try bind(sourceID.rawValue, to: mappingStatement, at: 1)
            try bind(asset.id.sha256, to: mappingStatement, at: 2)
            try bind(sourceURI ?? "", to: mappingStatement, at: 3)
            sqlite3_bind_double(mappingStatement, 4, Date().timeIntervalSince1970)
            try stepDone(mappingStatement)
        }
    }

    public func touch(assetID: ImageAssetID, at date: Date = Date()) throws {
        let statement = try prepare("UPDATE image_assets SET last_accessed_at = ?1 WHERE sha256 = ?2;")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_double(statement, 1, date.timeIntervalSince1970)
        try bind(assetID.sha256, to: statement, at: 2)
        try stepDone(statement)
    }

    public func setPinned(_ pinned: Bool, sourceID: ImageSourceID) throws {
        if pinned {
            let statement = try prepare("INSERT OR REPLACE INTO offline_pins(source_id, pinned_at) VALUES(?1, ?2);")
            defer { sqlite3_finalize(statement) }
            try bind(sourceID.rawValue, to: statement, at: 1)
            sqlite3_bind_double(statement, 2, Date().timeIntervalSince1970)
            try stepDone(statement)
        } else {
            let statement = try prepare("DELETE FROM offline_pins WHERE source_id = ?1;")
            defer { sqlite3_finalize(statement) }
            try bind(sourceID.rawValue, to: statement, at: 1)
            try stepDone(statement)
        }
    }

    public func isPinned(sourceID: ImageSourceID) throws -> Bool {
        let statement = try prepare("SELECT 1 FROM offline_pins WHERE source_id = ?1 LIMIT 1;")
        defer { sqlite3_finalize(statement) }
        try bind(sourceID.rawValue, to: statement, at: 1)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    public func assetRecords() throws -> [StoredAssetRecord] {
        let statement = try prepare("""
            SELECT a.sha256, a.width, a.height, a.format, a.byte_count,
                   a.relative_path, a.created_at, a.last_accessed_at,
                   EXISTS(
                     SELECT 1 FROM source_assets sa
                     JOIN offline_pins p ON p.source_id = sa.source_id
                     WHERE sa.asset_sha256 = a.sha256
                   )
            FROM image_assets a
            ORDER BY a.last_accessed_at ASC;
            """)
        defer { sqlite3_finalize(statement) }

        var records: [StoredAssetRecord] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let asset = try decodeAsset(statement)
            let lastAccess = Date(timeIntervalSince1970: sqlite3_column_double(statement, 7))
            let pinned = sqlite3_column_int(statement, 8) != 0
            records.append(StoredAssetRecord(asset: asset, lastAccessedAt: lastAccess, isPinned: pinned))
        }
        return records
    }


    public func upsert(_ records: [ScryfallImageRecord]) throws {
        guard !records.isEmpty else { return }
        try withTransaction {
            let sql = """
                INSERT INTO scryfall_image_records(
                    printing_id, face_index, small_uri, normal_uri, large_uri,
                    png_uri, art_crop_uri, border_crop_uri
                ) VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
                ON CONFLICT(printing_id, face_index) DO UPDATE SET
                    small_uri = excluded.small_uri,
                    normal_uri = excluded.normal_uri,
                    large_uri = excluded.large_uri,
                    png_uri = excluded.png_uri,
                    art_crop_uri = excluded.art_crop_uri,
                    border_crop_uri = excluded.border_crop_uri;
                """
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }

            for record in records {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                try bind(record.printingID.rawValue, to: statement, at: 1)
                sqlite3_bind_int(statement, 2, Int32(record.faceIndex))
                try bindOptional(record.imageURIs.small?.absoluteString, to: statement, at: 3)
                try bindOptional(record.imageURIs.normal?.absoluteString, to: statement, at: 4)
                try bindOptional(record.imageURIs.large?.absoluteString, to: statement, at: 5)
                try bindOptional(record.imageURIs.png?.absoluteString, to: statement, at: 6)
                try bindOptional(record.artCropURI?.absoluteString, to: statement, at: 7)
                try bindOptional(record.borderCropURI?.absoluteString, to: statement, at: 8)
                try stepDone(statement)

                if let setCode = record.setCode,
                   let collectorNumber = record.collectorNumber,
                   let cardName = record.cardName {
                    let indexStatement = try prepare("""
                        INSERT OR IGNORE INTO scryfall_printing_index(
                            set_code, collector_number, card_name, printing_id
                        ) VALUES(?1, ?2, ?3, ?4);
                        """)
                    defer { sqlite3_finalize(indexStatement) }
                    try bind(setCode, to: indexStatement, at: 1)
                    try bind(collectorNumber, to: indexStatement, at: 2)
                    try bind(cardName, to: indexStatement, at: 3)
                    try bind(record.printingID.rawValue, to: indexStatement, at: 4)
                    try stepDone(indexStatement)
                }
            }
        }
    }

    public func printingID(
        setCode: String,
        collectorNumber: String,
        cardName: String
    ) throws -> PrintingID? {
        let statement = try prepare("""
            SELECT printing_id
            FROM scryfall_printing_index
            WHERE set_code = ?1 COLLATE NOCASE
              AND collector_number = ?2 COLLATE NOCASE
              AND card_name = ?3 COLLATE NOCASE
            GROUP BY printing_id
            LIMIT 2;
            """)
        defer { sqlite3_finalize(statement) }
        try bind(setCode, to: statement, at: 1)
        try bind(collectorNumber, to: statement, at: 2)
        try bind(cardName, to: statement, at: 3)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let value = sqlite3_column_text(statement, 0) else { return nil }
        let identifier = String(cString: value)
        guard sqlite3_step(statement) == SQLITE_DONE else { return nil }
        return PrintingID(identifier)
    }

    public func imageRecord(
        for printingID: PrintingID,
        faceIndex: Int
    ) throws -> ScryfallImageRecord? {
        let statement = try prepare("""
            SELECT small_uri, normal_uri, large_uri, png_uri, art_crop_uri, border_crop_uri
            FROM scryfall_image_records
            WHERE printing_id = ?1 AND face_index = ?2 LIMIT 1;
            """)
        defer { sqlite3_finalize(statement) }
        try bind(printingID.rawValue, to: statement, at: 1)
        sqlite3_bind_int(statement, 2, Int32(faceIndex))
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }

        func url(_ column: Int32) -> URL? {
            guard let text = sqlite3_column_text(statement, column) else { return nil }
            return URL(string: String(cString: text))
        }
        return ScryfallImageRecord(
            printingID: printingID,
            faceIndex: faceIndex,
            imageURIs: ScryfallImageURIs(
                small: url(0), normal: url(1), large: url(2), png: url(3)
            ),
            artCropURI: url(4),
            borderCropURI: url(5)
        )
    }

    public func removeAsset(_ id: ImageAssetID) throws {
        let statement = try prepare("DELETE FROM image_assets WHERE sha256 = ?1;")
        defer { sqlite3_finalize(statement) }
        try bind(id.sha256, to: statement, at: 1)
        try stepDone(statement)
    }

    private func decodeAsset(_ statement: OpaquePointer) throws -> ImageAsset {
        guard let hashText = sqlite3_column_text(statement, 0),
              let formatText = sqlite3_column_text(statement, 3),
              let pathText = sqlite3_column_text(statement, 5),
              let format = ImageFormat(rawValue: String(cString: formatText)) else {
            throw CardImageError.database("Malformed image asset row.")
        }
        return ImageAsset(
            id: ImageAssetID(sha256: String(cString: hashText)),
            width: Int(sqlite3_column_int(statement, 1)),
            height: Int(sqlite3_column_int(statement, 2)),
            format: format,
            byteCount: Int64(sqlite3_column_int64(statement, 4)),
            relativePath: String(cString: pathText),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 6))
        )
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let database else { throw CardImageError.database("Database is closed.") }
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else { throw databaseError() }
        return statement
    }

    private func bind(_ value: String, to statement: OpaquePointer, at index: Int32) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let result = sqlite3_bind_text(statement, index, value, -1, transient)
        guard result == SQLITE_OK else { throw databaseError() }
    }

    private func bindOptional(_ value: String?, to statement: OpaquePointer, at index: Int32) throws {
        guard let value else {
            let result = sqlite3_bind_null(statement, index)
            guard result == SQLITE_OK else { throw databaseError() }
            return
        }
        try bind(value, to: statement, at: index)
    }

    private func stepDone(_ statement: OpaquePointer) throws {
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE else { throw databaseError() }
    }

    private func withTransaction(_ body: () throws -> Void) throws {
        guard let database else { throw CardImageError.database("Database is closed.") }
        try Self.execute(database, sql: "BEGIN IMMEDIATE;")
        do {
            try body()
            try Self.execute(database, sql: "COMMIT;")
        } catch {
            try? Self.execute(database, sql: "ROLLBACK;")
            throw error
        }
    }

    private func databaseError() -> CardImageError {
        guard let database, let message = sqlite3_errmsg(database) else {
            return .database("Unknown SQLite error.")
        }
        return .database(String(cString: message))
    }

    private static func execute(_ database: OpaquePointer, sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
        guard result == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(database))
            sqlite3_free(errorMessage)
            throw CardImageError.database(message)
        }
    }
}
