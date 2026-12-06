import 'dart:convert';

class RakUnit {
  final String code;
  final double contains;
  final double price;
  final double wholesalePrice;
  final int minWholesale;
  final String barcode;

  const RakUnit({
    required this.code,
    required this.contains,
    required this.price,
    this.wholesalePrice = 0,
    this.minWholesale = 0,
    this.barcode = '',
  });

  RakUnit copyWith({
    String? code,
    double? contains,
    double? price,
    double? wholesalePrice,
    int? minWholesale,
    String? barcode,
  }) {
    return RakUnit(
      code: code ?? this.code,
      contains: contains ?? this.contains,
      price: price ?? this.price,
      wholesalePrice: wholesalePrice ?? this.wholesalePrice,
      minWholesale: minWholesale ?? this.minWholesale,
      barcode: barcode ?? this.barcode,
    );
  }

  factory RakUnit.fromJson(Map<String, dynamic> json) => RakUnit(
        code: (json['code'] ?? 'PCS').toString(),
        contains: ((json['contains'] ?? 1) as num).toDouble(),
        price: ((json['price'] ?? 0) as num).toDouble(),
        wholesalePrice: ((json['wholesalePrice'] ?? 0) as num).toDouble(),
        minWholesale: ((json['minWholesale'] ?? 0) as num).toInt(),
        barcode: (json['barcode'] ?? '').toString().trim(),
      );

  Map<String, dynamic> toJson() => {
        'code': code,
        'contains': contains,
        'price': price,
        'wholesalePrice': wholesalePrice,
        'minWholesale': minWholesale,
        'barcode': barcode,
      };
}

class RakProduct {
  final String id;
  final String name;
  final String sku;
  final String barcode;
  final bool hasRealBarcode;
  final String category;
  final double price;
  final double costPrice;
  final double wholesalePrice;
  final int minWholesale;
  final double stock;
  final Map<String, double> stockByWarehouse;
  final String unit;
  final List<RakUnit> units;
  final String location;
  final String expiredDate;
  final bool isHppLocked;
  final String imageUrl;

  const RakProduct({
    required this.id,
    required this.name,
    required this.sku,
    required this.barcode,
    required this.hasRealBarcode,
    required this.category,
    required this.price,
    required this.costPrice,
    required this.wholesalePrice,
    required this.minWholesale,
    required this.stock,
    required this.stockByWarehouse,
    required this.unit,
    required this.units,
    required this.location,
    required this.expiredDate,
    required this.isHppLocked,
    required this.imageUrl,
  });

  RakProduct copyWith({
    String? barcode,
    bool? hasRealBarcode,
    double? price,
    double? costPrice,
    double? wholesalePrice,
    int? minWholesale,
    double? stock,
    Map<String, double>? stockByWarehouse,
    List<RakUnit>? units,
    String? location,
    String? expiredDate,
  }) {
    return RakProduct(
      id: id,
      name: name,
      sku: sku,
      barcode: barcode ?? this.barcode,
      hasRealBarcode: hasRealBarcode ?? this.hasRealBarcode,
      category: category,
      price: price ?? this.price,
      costPrice: costPrice ?? this.costPrice,
      wholesalePrice: wholesalePrice ?? this.wholesalePrice,
      minWholesale: minWholesale ?? this.minWholesale,
      stock: stock ?? this.stock,
      stockByWarehouse: stockByWarehouse ?? this.stockByWarehouse,
      unit: unit,
      units: units ?? this.units,
      location: location ?? this.location,
      expiredDate: expiredDate ?? this.expiredDate,
      isHppLocked: isHppLocked,
      imageUrl: imageUrl,
    );
  }

  double stockForWarehouse(String warehouseId) {
    if (stockByWarehouse.containsKey(warehouseId)) {
      return stockByWarehouse[warehouseId] ?? 0;
    }
    return warehouseId == 'gudang-utama' ? stock : 0;
  }

  /// Alasan singkat jika satuan belum lengkap (null jika sudah lengkap).
  String? get incompleteUnitReason {
    if (unit.trim().isEmpty) return 'Satuan dasar kosong';
    if (units.isEmpty) return 'Daftar satuan belum diatur';
    for (final u in units) {
      if (u.code.trim().isEmpty) return 'Kode satuan kosong';
      if (u.contains <= 0) return 'Isi ${u.code} belum diisi';
      if (u.price <= 0) return 'Harga ${u.code} masih 0';
    }
    return null;
  }

  bool get isExpiringSoon {
    if (expiredDate.trim().isEmpty) return false;
    final dt = DateTime.tryParse(expiredDate.trim());
    if (dt == null) return false;
    final diff = dt.difference(DateTime.now()).inDays;
    return diff <= 30;
  }

  static bool _barcodeTokensMatch(String candidateRaw, String queryRaw) {
    final q = queryRaw.trim().toLowerCase();
    if (q.isEmpty) return false;
    final qNoZero = q.replaceFirst(RegExp(r'^0+'), '');
    final isNumericQ = RegExp(r'^\d{8,}$').hasMatch(q);

    final tokens = candidateRaw
        .split(RegExp(r'[,;\s]+'))
        .map((s) => s.trim().toLowerCase())
        .where((s) => s.isNotEmpty);
    for (final c in tokens) {
      if (c == q) return true;
      if (isNumericQ && RegExp(r'^\d{8,}$').hasMatch(c)) {
        if (c.replaceFirst(RegExp(r'^0+'), '') == qNoZero) return true;
      }
    }
    return false;
  }

  ({RakProduct product, RakUnit? unit})? matchBarcodeExact(String query) {
    final q = query.trim();
    if (q.isEmpty) return null;
    for (final u in units) {
      if (_barcodeTokensMatch(u.barcode, q)) {
        return (product: this, unit: u);
      }
    }
    if (_barcodeTokensMatch(barcode, q) || _barcodeTokensMatch(sku, q)) {
      return (product: this, unit: null);
    }
    return null;
  }

  bool matchesSearch(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (name.toLowerCase().contains(q) ||
        sku.toLowerCase().contains(q) ||
        barcode.toLowerCase().contains(q) ||
        location.toLowerCase().contains(q)) {
      return true;
    }
    return units.any((u) => u.barcode.toLowerCase().contains(q));
  }

  factory RakProduct.fromJson(Map<String, dynamic> json) {
    final rawStock = json['stockByWarehouse'] as Map<String, dynamic>? ?? {};
    return RakProduct(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      sku: (json['sku'] ?? '').toString(),
      barcode: (json['barcode'] ?? '').toString().trim(),
      hasRealBarcode: json['hasRealBarcode'] == true,
      category: (json['category'] ?? 'Lainnya').toString(),
      price: ((json['price'] ?? 0) as num).toDouble(),
      costPrice: ((json['costPrice'] ?? 0) as num).toDouble(),
      wholesalePrice: ((json['wholesalePrice'] ?? 0) as num).toDouble(),
      minWholesale: ((json['minWholesale'] ?? 10) as num).toInt(),
      stock: ((json['stock'] ?? 0) as num).toDouble(),
      stockByWarehouse: rawStock.map((k, v) => MapEntry(k, (v as num).toDouble())),
      unit: (json['unit'] ?? 'PCS').toString(),
      units: (json['units'] as List<dynamic>? ?? [])
          .map((e) => RakUnit.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      location: (json['location'] ?? '').toString().trim(),
      expiredDate: (json['expiredDate'] ?? '').toString().trim(),
      isHppLocked: json['isHppLocked'] == true,
      imageUrl: (json['imageUrl'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toDbRow() => {
        'id': id,
        'name': name,
        'sku': sku,
        'barcode': barcode,
        'has_real_barcode': hasRealBarcode ? 1 : 0,
        'category': category,
        'price': price,
        'cost_price': costPrice,
        'wholesale_price': wholesalePrice,
        'min_wholesale': minWholesale,
        'stock': stock,
        'stock_by_warehouse_json': jsonEncode(stockByWarehouse),
        'unit': unit,
        'units_json': jsonEncode(units.map((u) => u.toJson()).toList()),
        'location': location,
        'expired_date': expiredDate,
        'is_hpp_locked': isHppLocked ? 1 : 0,
        'image_url': imageUrl,
      };

  factory RakProduct.fromDbRow(Map<String, dynamic> row) {
    final stockMapRaw = jsonDecode((row['stock_by_warehouse_json'] ?? '{}').toString()) as Map<String, dynamic>;
    final unitsRaw = jsonDecode((row['units_json'] ?? '[]').toString()) as List<dynamic>;
    return RakProduct(
      id: row['id'].toString(),
      name: row['name'].toString(),
      sku: (row['sku'] ?? '').toString(),
      barcode: (row['barcode'] ?? '').toString(),
      hasRealBarcode: (row['has_real_barcode'] ?? 0) == 1,
      category: (row['category'] ?? 'Lainnya').toString(),
      price: (row['price'] as num).toDouble(),
      costPrice: (row['cost_price'] as num?)?.toDouble() ?? 0,
      wholesalePrice: (row['wholesale_price'] as num).toDouble(),
      minWholesale: (row['min_wholesale'] as num).toInt(),
      stock: (row['stock'] as num).toDouble(),
      stockByWarehouse: stockMapRaw.map((k, v) => MapEntry(k, (v as num).toDouble())),
      unit: (row['unit'] ?? 'PCS').toString(),
      units: unitsRaw.map((e) => RakUnit.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
      location: (row['location'] ?? '').toString(),
      expiredDate: (row['expired_date'] ?? '').toString(),
      isHppLocked: (row['is_hpp_locked'] ?? 0) == 1,
      imageUrl: (row['image_url'] ?? '').toString(),
    );
  }
}

class RakWarehouse {
  final String id;
  final String name;
  final bool isMain;

  const RakWarehouse({required this.id, required this.name, this.isMain = false});

  factory RakWarehouse.fromJson(Map<String, dynamic> json) => RakWarehouse(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        isMain: json['isMain'] == true || json['id'] == 'gudang-utama',
      );
}

class DailyCheckStatus {
  final double physicalStock;
  final double diff;
  final String checkedAt;
  final String checkedBy;

  const DailyCheckStatus({
    required this.physicalStock,
    required this.diff,
    required this.checkedAt,
    required this.checkedBy,
  });

  factory DailyCheckStatus.fromJson(Map<String, dynamic> json) => DailyCheckStatus(
        physicalStock: ((json['physicalStock'] ?? 0) as num).toDouble(),
        diff: ((json['diff'] ?? 0) as num).toDouble(),
        checkedAt: (json['checkedAt'] ?? '').toString(),
        checkedBy: (json['checkedBy'] ?? '').toString(),
      );
}

