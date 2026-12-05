import 'dart:convert';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../models/pos_models.dart';

class LocalDb {
  LocalDb._();
  static final LocalDb instance = LocalDb._();

  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = await getApplicationSupportDirectory();
    final dbPath = p.join(dir.path, 'atayatoko_pos.db');
    _db = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 3,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE products (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL,
              sku TEXT,
              barcode TEXT,
              category TEXT,
              price REAL,
              cost_price REAL,
              wholesale_price REAL,
              min_wholesale INTEGER,
              stock REAL,
              stock_by_warehouse_json TEXT,
              unit TEXT,
              units_json TEXT,
              tiers_json TEXT,
              variant_name TEXT,
              image_url TEXT
            )
          ''');
          await db.execute('CREATE INDEX idx_products_barcode ON products(barcode)');
          await db.execute('CREATE INDEX idx_products_sku ON products(sku)');
          await db.execute('''
            CREATE TABLE categories (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL,
              icon TEXT,
              sort_order INTEGER
            )
          ''');
          await db.execute('''
            CREATE TABLE warehouses (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE orders_queue (
              order_id TEXT PRIMARY KEY,
              payload_json TEXT NOT NULL,
              created_at TEXT NOT NULL,
              sync_status TEXT NOT NULL
            )
          ''');
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            try {
              await db.execute('ALTER TABLE products ADD COLUMN image_url TEXT');
            } catch (_) {}
          }
          if (oldVersion < 3) {
            try {
              await db.execute('ALTER TABLE products ADD COLUMN cost_price REAL DEFAULT 0');
            } catch (_) {}
          }
        },
      ),
    );
    return _db!;
  }

  Future<void> saveCatalog({
    required List<PosProduct> products,
    required List<PosCategory> categories,
    required List<PosWarehouse> warehouses,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('products');
      for (final prod in products) {
        await txn.insert('products', prod.toDbRow(), conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await txn.delete('categories');
      for (final cat in categories) {
        await txn.insert(
          'categories',
          {'id': cat.id, 'name': cat.name, 'icon': cat.icon, 'sort_order': cat.sortOrder},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await txn.delete('warehouses');
      for (final w in warehouses) {
        await txn.insert(
          'warehouses',
          {'id': w.id, 'name': w.name},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  Future<List<PosProduct>> getProducts() async {
    final db = await database;
    final rows = await db.query('products', orderBy: 'name ASC');
    return rows.map(PosProduct.fromDbRow).toList();
  }

  Future<List<PosCategory>> getCategories() async {
    final db = await database;
    final rows = await db.query('categories', orderBy: 'sort_order ASC, name ASC');
    return rows
        .map((r) => PosCategory(
              id: r['id'].toString(),
              name: r['name'].toString(),
              icon: (r['icon'] ?? '📦').toString(),
              sortOrder: (r['sort_order'] as num?)?.toInt() ?? 999,
            ))
        .toList();
  }

  Future<List<PosWarehouse>> getWarehouses() async {
    final db = await database;
    final rows = await db.query('warehouses', orderBy: 'name ASC');
    return rows
        .map((r) => PosWarehouse(id: r['id'].toString(), name: r['name'].toString()))
        .toList();
  }

  Future<void> enqueueOrder(String orderId, Map<String, dynamic> payload, {String status = 'PENDING'}) async {
    final db = await database;
    await db.insert(
      'orders_queue',
      {
        'order_id': orderId,
        'payload_json': jsonEncode(payload),
        'created_at': DateTime.now().toIso8601String(),
        'sync_status': status,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> markOrderSynced(String orderId) async {
    final db = await database;
    await db.update(
      'orders_queue',
      {'sync_status': 'SYNCED'},
      where: 'order_id = ?',
      whereArgs: [orderId],
    );
  }

  Future<List<PendingOrder>> getPendingOrders() async {
    final db = await database;
    final rows = await db.query(
      'orders_queue',
      where: "sync_status = 'PENDING'",
      orderBy: 'created_at ASC',
    );
    return rows
        .map((r) => PendingOrder(
              orderId: r['order_id'].toString(),
              payload: jsonDecode(r['payload_json'].toString()) as Map<String, dynamic>,
              createdAt: r['created_at'].toString(),
              status: r['sync_status'].toString(),
            ))
        .toList();
  }

  Future<List<PendingOrder>> getRecentLocalOrders({int limit = 100}) async {
    final db = await database;
    final rows = await db.query(
      'orders_queue',
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return rows
        .map((r) => PendingOrder(
              orderId: r['order_id'].toString(),
              payload: jsonDecode(r['payload_json'].toString()) as Map<String, dynamic>,
              createdAt: r['created_at'].toString(),
              status: r['sync_status'].toString(),
            ))
        .toList();
  }
}
