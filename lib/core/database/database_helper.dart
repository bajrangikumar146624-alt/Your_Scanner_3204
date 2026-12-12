import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:your_scanner/models/scanned_document.dart';

class DatabaseHelper {
  DatabaseHelper._internal();
  static final DatabaseHelper instance = DatabaseHelper._internal();

  static const _dbName = 'your_scanner.db';
  static const _dbVersion = 1;
  static const tableDocuments = 'documents';

  Database? _database;

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDatabase();
    return _database!;
  }

  Future<Database> _initDatabase() async {
    final dbDir = await getDatabasesPath();
    final dbPath = p.join(dbDir, _dbName);
    return openDatabase(
      dbPath,
      version: _dbVersion,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE $tableDocuments (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            file_path TEXT NOT NULL,
            thumbnail_path TEXT,
            file_size_bytes INTEGER NOT NULL DEFAULT 0,
            page_count INTEGER NOT NULL DEFAULT 1,
            is_locked INTEGER NOT NULL DEFAULT 0,
            ocr_text TEXT NOT NULL DEFAULT '',
            page_size TEXT NOT NULL DEFAULT 'A4',
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            search_date TEXT NOT NULL DEFAULT '',
            page_image_paths TEXT NOT NULL DEFAULT '[]'
          )
        ''');
        await db.execute(
          'CREATE INDEX idx_documents_updated ON $tableDocuments (updated_at DESC)',
        );
        await db.execute(
          'CREATE INDEX idx_documents_title ON $tableDocuments (title)',
        );
      },
    );
  }

  Future<int> insertDocument(ScannedDocument doc) async {
    final db = await database;
    return db.insert(
      tableDocuments,
      doc.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<int> updateDocument(ScannedDocument doc) async {
    if (doc.id == null) return 0;
    final db = await database;
    return db.update(
      tableDocuments,
      doc.toMap(),
      where: 'id = ?',
      whereArgs: [doc.id],
    );
  }

  Future<int> deleteDocument(int id) async {
    final db = await database;
    return db.delete(
      tableDocuments,
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<List<ScannedDocument>> getDocuments({int? limit}) async {
    final db = await database;
    final rows = await db.query(
      tableDocuments,
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return rows.map(ScannedDocument.fromMap).toList();
  }

  Future<List<ScannedDocument>> searchDocuments(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return getDocuments();
    }
    final db = await database;
    final like = '%$trimmed%';
    final rows = await db.query(
      tableDocuments,
      where: 'title LIKE ? OR ocr_text LIKE ? OR search_date LIKE ?',
      whereArgs: [like, like, like],
      orderBy: 'updated_at DESC',
    );
    return rows.map(ScannedDocument.fromMap).toList();
  }

  Future<ScannedDocument?> getDocumentById(int id) async {
    final db = await database;
    final rows = await db.query(
      tableDocuments,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return ScannedDocument.fromMap(rows.first);
  }
}
