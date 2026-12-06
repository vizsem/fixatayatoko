import 'dart:convert';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../models/rak_models.dart';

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
        version: 1,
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
}

