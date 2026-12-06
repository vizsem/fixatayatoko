import 'dart:convert';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../models/rak_models.dart';

class PendingSyncItem {
  final int id;
  final String actionType; // 'daily_check' | 'update_details' | 'update_barcode'
  final String productId;
  final Map<String, dynamic> payload;
  final String createdAt;

  const PendingSyncItem({
    required this.id,
    required this.actionType,
    required this.productId,
    required this.payload,
    required this.createdAt,
  });
}

class RakLocalDb {
  RakLocalDb._();
  static final RakLocalDb instance = RakLocalDb._();

  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = await getApplicationSupportDirectory();
    final dbPath = p.join(dir.path, 'atayatoko_admin_rak.db');
    _db = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 2,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE products (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL,
              sku TEXT,
              barcode TEXT,
              has_real_barcode INTEGER,
              category TEXT,
              price REAL,
              cost_price REAL,
              wholesale_price REAL,
              min_wholesale INTEGER,
              stock REAL,
              stock_by_warehouse_json TEXT,
              unit TEXT,
              units_json TEXT,
              location TEXT,
              expired_date TEXT,
              is_hpp_locked INTEGER,
              image_url TEXT
            )
          ''');
          await db.execute('''
            CREATE TABLE warehouses (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL,
              is_main INTEGER
            )
          ''');
          await db.execute('''
            CREATE TABLE sync_queue (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              action_type TEXT NOT NULL,
              product_id TEXT NOT NULL,
              payload_json TEXT NOT NULL,
              created_at TEXT NOT NULL
            )
          ''');
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            await db.execute('''
              CREATE TABLE IF NOT EXISTS sync_queue (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                action_type TEXT NOT NULL,
                product_id TEXT NOT NULL,
                payload_json TEXT NOT NULL,
                created_at TEXT NOT NULL
              )
            ''');
          }
        },
      ),
    );
    return _db!;
  }

  Future<void> saveCatalog({
    required List<RakProduct> products,
    required List<RakWarehouse> warehouses,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('products');
      for (final prod in products) {
        await txn.insert('products', prod.toDbRow(), conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await txn.delete('warehouses');
      for (final wh in warehouses) {
        await txn.insert(
          'warehouses',
          {'id': wh.id, 'name': wh.name, 'is_main': wh.isMain ? 1 : 0},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  Future<void> upsertProduct(RakProduct prod) async {
    final db = await database;
    await db.insert('products', prod.toDbRow(), conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<({List<RakProduct> products, List<RakWarehouse> warehouses})> loadCatalog() async {
    final db = await database;
    final pRows = await db.query('products', orderBy: 'name ASC');
    final wRows = await db.query('warehouses', orderBy: 'is_main DESC, name ASC');
    return (
      products: pRows.map((r) => RakProduct.fromDbRow(r)).toList(),
      warehouses: wRows
          .map((w) => RakWarehouse(
                id: w['id'].toString(),
                name: w['name'].toString(),
                isMain: (w['is_main'] ?? 0) == 1,
              ))
          .toList(),
    );
  }

  Future<void> enqueueSync({
    required String actionType,
    required String productId,
    required Map<String, dynamic> payload,
  }) async {
    final db = await database;
    await db.insert('sync_queue', {
      'action_type': actionType,
      'product_id': productId,
      'payload_json': jsonEncode(payload),
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  Future<List<PendingSyncItem>> getPendingSyncs() async {
    final db = await database;
    final rows = await db.query('sync_queue', orderBy: 'id ASC');
    return rows
        .map((r) => PendingSyncItem(
              id: (r['id'] as num).toInt(),
              actionType: r['action_type'].toString(),
              productId: r['product_id'].toString(),
              payload: Map<String, dynamic>.from(jsonDecode(r['payload_json'].toString()) as Map),
              createdAt: r['created_at'].toString(),
            ))
        .toList();
  }

  Future<void> removePendingSync(int id) async {
    final db = await database;
    await db.delete('sync_queue', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> clearAllCache() async {
    final db = await database;
    await db.delete('products');
    await db.delete('warehouses');
  }
}
