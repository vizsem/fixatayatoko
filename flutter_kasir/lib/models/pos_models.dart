import 'dart:convert';

class PriceTier {
  final int minQty;
  final double price;

  const PriceTier({required this.minQty, required this.price});

  factory PriceTier.fromJson(Map<String, dynamic> json) => PriceTier(
        minQty: (json['minQty'] ?? json['min'] ?? 0) is num
            ? (json['minQty'] ?? json['min'] ?? 0).toInt()
            : int.tryParse('${json['minQty'] ?? 0}') ?? 0,
        price: (json['price'] ?? 0) is num
            ? (json['price'] ?? 0).toDouble()
            : double.tryParse('${json['price'] ?? 0}') ?? 0,
      );

  Map<String, dynamic> toJson() => {'minQty': minQty, 'price': price};
}

class ProductUnit {
  final String code;
  final double contains;
  final double price;
  final double wholesalePrice;
  final int minWholesale;
  final List<PriceTier> tiers;

  const ProductUnit({
    required this.code,
    required this.contains,
    required this.price,
    this.wholesalePrice = 0,
    this.minWholesale = 0,
    this.tiers = const [],
  });

  factory ProductUnit.fromJson(Map<String, dynamic> json) => ProductUnit(
        code: (json['code'] ?? 'PCS').toString(),
        contains: ((json['contains'] ?? 1) as num).toDouble(),
        price: ((json['price'] ?? 0) as num).toDouble(),
        wholesalePrice: ((json['wholesalePrice'] ?? 0) as num).toDouble(),
        minWholesale: ((json['minWholesale'] ?? 0) as num).toInt(),
        tiers: (json['tiers'] as List<dynamic>? ?? [])
            .map((e) => PriceTier.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );

  Map<String, dynamic> toJson() => {
        'code': code,
        'contains': contains,
        'price': price,
        'wholesalePrice': wholesalePrice,
        'minWholesale': minWholesale,
        'tiers': tiers.map((t) => t.toJson()).toList(),
      };
}

class PosProduct {
  final String id;
  final String name;
  final String sku;
  final String barcode;
  final String category;
  final double price;
  final double wholesalePrice;
  final int minWholesale;
  final double stock;
  final Map<String, double> stockByWarehouse;
  final String unit;
  final List<ProductUnit> units;
  final List<PriceTier> tiers;
  final String? variantName;

  const PosProduct({
    required this.id,
    required this.name,
    required this.sku,
    required this.barcode,
    required this.category,
    required this.price,
    required this.wholesalePrice,
    required this.minWholesale,
    required this.stock,
    required this.stockByWarehouse,
    required this.unit,
    required this.units,
    required this.tiers,
    this.variantName,
  });

  List<ProductUnit> get availableUnits {
    if (units.isNotEmpty) return units;
    return [
      ProductUnit(
        code: unit,
        contains: 1,
        price: price,
        wholesalePrice: wholesalePrice,
        minWholesale: minWholesale,
        tiers: tiers,
      )
    ];
  }

  double stockForWarehouse(String warehouseId) {
    if (stockByWarehouse.containsKey(warehouseId)) {
      return stockByWarehouse[warehouseId] ?? stock;
    }
    return stock;
  }

  double resolvePrice(ProductUnit selectedUnit, double qty) {
    double resolved = selectedUnit.price > 0 ? selectedUnit.price : price * selectedUnit.contains;
    final activeTiers = selectedUnit.tiers.isNotEmpty ? selectedUnit.tiers : (selectedUnit.contains == 1 ? tiers : <PriceTier>[]);
    if (activeTiers.isNotEmpty) {
      final sorted = [...activeTiers]..sort((a, b) => b.minQty.compareTo(a.minQty));
      for (final tier in sorted) {
        if (qty >= tier.minQty && tier.price > 0) {
          return tier.price;
        }
      }
    }
    final minWh = selectedUnit.minWholesale > 0 ? selectedUnit.minWholesale : minWholesale;
    final whPrice = selectedUnit.wholesalePrice > 0 ? selectedUnit.wholesalePrice : (selectedUnit.contains == 1 ? wholesalePrice : 0.0);
    if (whPrice > 0 && minWh > 0 && qty >= minWh) {
      return whPrice;
    }
    return resolved;
  }

  factory PosProduct.fromJson(Map<String, dynamic> json) {
    final rawStockMap = json['stockByWarehouse'] as Map<String, dynamic>? ?? {};
    final stockMap = rawStockMap.map((k, v) => MapEntry(k, (v as num).toDouble()));
    return PosProduct(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      sku: (json['sku'] ?? '').toString(),
      barcode: (json['barcode'] ?? '').toString(),
      category: (json['category'] ?? 'Lainnya').toString(),
      price: ((json['price'] ?? 0) as num).toDouble(),
      wholesalePrice: ((json['wholesalePrice'] ?? 0) as num).toDouble(),
      minWholesale: ((json['minWholesale'] ?? 10) as num).toInt(),
      stock: ((json['stock'] ?? 0) as num).toDouble(),
      stockByWarehouse: stockMap,
      unit: (json['unit'] ?? 'PCS').toString(),
      units: (json['units'] as List<dynamic>? ?? [])
          .map((e) => ProductUnit.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      tiers: (json['tiers'] as List<dynamic>? ?? [])
          .map((e) => PriceTier.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      variantName: json['variantName']?.toString(),
    );
  }

  Map<String, dynamic> toDbRow() => {
        'id': id,
        'name': name,
        'sku': sku,
        'barcode': barcode,
        'category': category,
        'price': price,
        'wholesale_price': wholesalePrice,
        'min_wholesale': minWholesale,
        'stock': stock,
        'stock_by_warehouse_json': jsonEncode(stockByWarehouse),
        'unit': unit,
        'units_json': jsonEncode(units.map((u) => u.toJson()).toList()),
        'tiers_json': jsonEncode(tiers.map((t) => t.toJson()).toList()),
        'variant_name': variantName ?? '',
      };

  factory PosProduct.fromDbRow(Map<String, dynamic> row) {
    final stockMapRaw = jsonDecode((row['stock_by_warehouse_json'] ?? '{}').toString()) as Map<String, dynamic>;
    final unitsRaw = jsonDecode((row['units_json'] ?? '[]').toString()) as List<dynamic>;
    final tiersRaw = jsonDecode((row['tiers_json'] ?? '[]').toString()) as List<dynamic>;
    return PosProduct(
      id: row['id'].toString(),
      name: row['name'].toString(),
      sku: (row['sku'] ?? '').toString(),
      barcode: (row['barcode'] ?? '').toString(),
      category: (row['category'] ?? 'Lainnya').toString(),
      price: (row['price'] as num).toDouble(),
      wholesalePrice: (row['wholesale_price'] as num).toDouble(),
      minWholesale: (row['min_wholesale'] as num).toInt(),
      stock: (row['stock'] as num).toDouble(),
      stockByWarehouse: stockMapRaw.map((k, v) => MapEntry(k, (v as num).toDouble())),
      unit: (row['unit'] ?? 'PCS').toString(),
      units: unitsRaw.map((e) => ProductUnit.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
      tiers: tiersRaw.map((e) => PriceTier.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
      variantName: (row['variant_name'] ?? '').toString().isEmpty ? null : row['variant_name'].toString(),
    );
  }
}

class PosCategory {
  final String id;
  final String name;
  final String icon;
  final int sortOrder;

  const PosCategory({
    required this.id,
    required this.name,
    required this.icon,
    required this.sortOrder,
  });

  factory PosCategory.fromJson(Map<String, dynamic> json) => PosCategory(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        icon: (json['icon'] ?? '📦').toString(),
        sortOrder: ((json['sortOrder'] ?? 999) as num).toInt(),
      );
}

class PosWarehouse {
  final String id;
  final String name;

  const PosWarehouse({required this.id, required this.name});

  factory PosWarehouse.fromJson(Map<String, dynamic> json) => PosWarehouse(
        id: (json['id'] ?? 'gudang-utama').toString(),
        name: (json['name'] ?? 'Gudang Utama').toString(),
      );
}

class CartItem {
  final PosProduct product;
  ProductUnit selectedUnit;
  double quantity;

  CartItem({
    required this.product,
    required this.selectedUnit,
    this.quantity = 1,
  });

  double get unitPrice => product.resolvePrice(selectedUnit, quantity);
  double get lineTotal => unitPrice * quantity;
}

class PendingOrder {
  final String orderId;
  final Map<String, dynamic> payload;
  final String createdAt;
  final String status; // 'PENDING' | 'SYNCED'

  const PendingOrder({
    required this.orderId,
    required this.payload,
    required this.createdAt,
    required this.status,
  });
}

