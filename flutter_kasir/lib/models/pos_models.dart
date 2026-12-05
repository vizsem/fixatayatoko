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
  final String barcode;
  final List<PriceTier> tiers;

  const ProductUnit({
    required this.code,
    required this.contains,
    required this.price,
    this.wholesalePrice = 0,
    this.minWholesale = 0,
    this.barcode = '',
    this.tiers = const [],
  });

  factory ProductUnit.fromJson(Map<String, dynamic> json) => ProductUnit(
        code: (json['code'] ?? 'PCS').toString(),
        contains: ((json['contains'] ?? 1) as num).toDouble(),
        price: ((json['price'] ?? 0) as num).toDouble(),
        wholesalePrice: ((json['wholesalePrice'] ?? 0) as num).toDouble(),
        minWholesale: ((json['minWholesale'] ?? 0) as num).toInt(),
        barcode: (json['barcode'] ?? '').toString().trim(),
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
        'barcode': barcode,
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
  final double costPrice;
  final double wholesalePrice;
  final int minWholesale;
  final double stock;
  final Map<String, double> stockByWarehouse;
  final String unit;
  final List<ProductUnit> units;
  final List<PriceTier> tiers;
  final String? variantName;
  final String imageUrl;

  const PosProduct({
    required this.id,
    required this.name,
    required this.sku,
    required this.barcode,
    required this.category,
    required this.price,
    this.costPrice = 0,
    required this.wholesalePrice,
    required this.minWholesale,
    required this.stock,
    required this.stockByWarehouse,
    required this.unit,
    required this.units,
    required this.tiers,
    this.variantName,
    this.imageUrl = '',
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
        barcode: barcode,
        tiers: tiers,
      )
    ];
  }

  /// Mencari kecocokan exact pada barcode/SKU utama maupun barcode per-satuan.
  ({PosProduct product, ProductUnit? unit})? matchBarcodeExact(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return null;
    if (barcode.trim().toLowerCase() == q || sku.trim().toLowerCase() == q) {
      return (product: this, unit: null);
    }
    for (final u in units) {
      if (u.barcode.trim().toLowerCase() == q) {
        return (product: this, unit: u);
      }
    }
    return null;
  }

  /// Pencarian substring pada nama, SKU, barcode utama, dan barcode per-satuan.
  bool matchesSearchQuery(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (name.toLowerCase().contains(q) ||
        sku.toLowerCase().contains(q) ||
        barcode.toLowerCase().contains(q)) {
      return true;
    }
    return units.any((u) => u.barcode.toLowerCase().contains(q));
  }

  bool get hasWholesaleOrTier =>
      wholesalePrice > 0 ||
      tiers.isNotEmpty ||
      units.any((u) => u.wholesalePrice > 0 || u.tiers.isNotEmpty);

  double stockForWarehouse(String warehouseId) {
    if (stockByWarehouse.containsKey(warehouseId)) {
      return stockByWarehouse[warehouseId] ?? stock;
    }
    return stock;
  }

  double otherWarehousesStock(String activeWarehouseId) {
    double sum = 0;
    for (final entry in stockByWarehouse.entries) {
      if (entry.key != activeWarehouseId && entry.value > 0) {
        sum += entry.value;
      }
    }
    return sum;
  }

  double baseUnitPrice(ProductUnit selectedUnit) {
    return selectedUnit.price > 0 ? selectedUnit.price : price * selectedUnit.contains;
  }

  double resolvePrice(ProductUnit selectedUnit, double qty) {
    final resolved = baseUnitPrice(selectedUnit);
    final activeTiers = selectedUnit.tiers.isNotEmpty
        ? selectedUnit.tiers
        : (selectedUnit.contains == 1 ? tiers : <PriceTier>[]);
    if (activeTiers.isNotEmpty) {
      final sorted = [...activeTiers]..sort((a, b) => b.minQty.compareTo(a.minQty));
      for (final tier in sorted) {
        if (qty >= tier.minQty && tier.price > 0) {
          return tier.price;
        }
      }
    }
    final minWh = selectedUnit.minWholesale > 0 ? selectedUnit.minWholesale : minWholesale;
    final whPrice = selectedUnit.wholesalePrice > 0
        ? selectedUnit.wholesalePrice
        : (selectedUnit.contains == 1 ? wholesalePrice : 0.0);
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
      costPrice: ((json['costPrice'] ?? 0) as num).toDouble(),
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
      imageUrl: (json['imageUrl'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toDbRow() => {
        'id': id,
        'name': name,
        'sku': sku,
        'barcode': barcode,
        'category': category,
        'price': price,
        'cost_price': costPrice,
        'wholesale_price': wholesalePrice,
        'min_wholesale': minWholesale,
        'stock': stock,
        'stock_by_warehouse_json': jsonEncode(stockByWarehouse),
        'unit': unit,
        'units_json': jsonEncode(units.map((u) => u.toJson()).toList()),
        'tiers_json': jsonEncode(tiers.map((t) => t.toJson()).toList()),
        'variant_name': variantName ?? '',
        'image_url': imageUrl,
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
      costPrice: (row['cost_price'] as num?)?.toDouble() ?? 0,
      wholesalePrice: (row['wholesale_price'] as num).toDouble(),
      minWholesale: (row['min_wholesale'] as num).toInt(),
      stock: (row['stock'] as num).toDouble(),
      stockByWarehouse: stockMapRaw.map((k, v) => MapEntry(k, (v as num).toDouble())),
      unit: (row['unit'] ?? 'PCS').toString(),
      units: unitsRaw.map((e) => ProductUnit.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
      tiers: tiersRaw.map((e) => PriceTier.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
      variantName: (row['variant_name'] ?? '').toString().isEmpty ? null : row['variant_name'].toString(),
      imageUrl: (row['image_url'] ?? '').toString(),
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

  double get normalPrice => product.baseUnitPrice(selectedUnit);
  double get unitPrice => product.resolvePrice(selectedUnit, quantity);
  double get lineTotal => unitPrice * quantity;
  double get wholesaleSavings => ((normalPrice - unitPrice) * quantity).clamp(0, double.infinity);
}

class HeldOrder {
  final String id;
  final String customerName;
  final double discount;
  final List<CartItem> items;
  final DateTime createdAt;

  const HeldOrder({
    required this.id,
    required this.customerName,
    required this.discount,
    required this.items,
    required this.createdAt,
  });

  double get total {
    final sub = items.fold<double>(0, (s, e) => s + e.lineTotal);
    return (sub - discount).clamp(0, double.infinity);
  }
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

class ShiftSession {
  final String id;
  final String cashierEmail;
  final DateTime openedAt;
  final double openingCash;

  const ShiftSession({
    required this.id,
    required this.cashierEmail,
    required this.openedAt,
    required this.openingCash,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'cashierEmail': cashierEmail,
        'openedAt': openedAt.toIso8601String(),
        'openingCash': openingCash,
      };

  factory ShiftSession.fromJson(Map<String, dynamic> json) => ShiftSession(
        id: (json['id'] ?? '').toString(),
        cashierEmail: (json['cashierEmail'] ?? '').toString(),
        openedAt: DateTime.tryParse((json['openedAt'] ?? '').toString()) ?? DateTime.now(),
        openingCash: ((json['openingCash'] ?? 0) as num).toDouble(),
      );
}

class PosSupplier {
  final String id;
  final String name;
  final String phone;
  final String address;
  final String contactName;
  final int totalOrders;

  const PosSupplier({
    required this.id,
    required this.name,
    this.phone = '',
    this.address = '',
    this.contactName = '',
    this.totalOrders = 0,
  });

  factory PosSupplier.fromJson(Map<String, dynamic> json) => PosSupplier(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? 'Supplier').toString(),
        phone: (json['phone'] ?? '').toString(),
        address: (json['address'] ?? '').toString(),
        contactName: (json['contactName'] ?? '').toString(),
        totalOrders: ((json['totalOrders'] ?? 0) as num).toInt(),
      );
}

class PoDraftItem {
  final PosProduct product;
  ProductUnit selectedUnit;
  double quantity;
  double unitPrice;

  PoDraftItem({
    required this.product,
    required this.selectedUnit,
    this.quantity = 1,
    required this.unitPrice,
  });

  double get lineTotal => quantity * unitPrice;
  double get lastModalForUnit => product.costPrice * selectedUnit.contains;
  bool get isPriceIncreased => lastModalForUnit > 0 && unitPrice > lastModalForUnit;
}

class PurchaseOrderItem {
  final String id;
  final String? productId;
  final String name;
  final String unit;
  final double quantity;
  final double unitPrice;
  final double totalPrice;
  final double conversion;
  final double receivedQuantityBase;

  const PurchaseOrderItem({
    required this.id,
    this.productId,
    required this.name,
    required this.unit,
    required this.quantity,
    required this.unitPrice,
    required this.totalPrice,
    required this.conversion,
    required this.receivedQuantityBase,
  });

  double get orderedBase => quantity * (conversion > 0 ? conversion : 1);
  double get remainingBase => (orderedBase - receivedQuantityBase).clamp(0, double.infinity);

  factory PurchaseOrderItem.fromJson(Map<String, dynamic> json) {
    final prod = Map<String, dynamic>.from(json['product'] as Map? ?? {});
    return PurchaseOrderItem(
      id: (json['id'] ?? '').toString(),
      productId: json['productId']?.toString(),
      name: (prod['name'] ?? json['name'] ?? 'Produk').toString(),
      unit: (prod['unit'] ?? json['unit'] ?? 'PCS').toString(),
      quantity: ((json['quantity'] ?? 1) as num).toDouble(),
      unitPrice: ((json['unitPrice'] ?? 0) as num).toDouble(),
      totalPrice: ((json['totalPrice'] ?? 0) as num).toDouble(),
      conversion: ((json['conversion'] ?? 1) as num).toDouble(),
      receivedQuantityBase: ((json['receivedQuantityBase'] ?? 0) as num).toDouble(),
    );
  }
}

class PurchaseOrderSummary {
  final String id;
  final String poNumber;
  final String status;
  final String paymentStatus;
  final double totalAmount;
  final String supplierId;
  final String supplierName;
  final String warehouseId;
  final String createdAt;
  final List<PurchaseOrderItem> items;

  const PurchaseOrderSummary({
    required this.id,
    required this.poNumber,
    required this.status,
    required this.paymentStatus,
    required this.totalAmount,
    required this.supplierId,
    required this.supplierName,
    required this.warehouseId,
    required this.createdAt,
    required this.items,
  });

  factory PurchaseOrderSummary.fromJson(Map<String, dynamic> json) {
    final sup = Map<String, dynamic>.from(json['supplier'] as Map? ?? {});
    return PurchaseOrderSummary(
      id: (json['id'] ?? '').toString(),
      poNumber: (json['poNumber'] ?? json['id'] ?? '').toString(),
      status: (json['status'] ?? 'DRAFT').toString().toUpperCase(),
      paymentStatus: (json['paymentStatus'] ?? 'HUTANG').toString().toUpperCase(),
      totalAmount: ((json['totalAmount'] ?? 0) as num).toDouble(),
      supplierId: (json['supplierId'] ?? sup['id'] ?? '').toString(),
      supplierName: (sup['name'] ?? json['supplierName'] ?? 'Supplier').toString(),
      warehouseId: (json['warehouseId'] ?? 'gudang-utama').toString(),
      createdAt: (json['createdAt'] ?? '').toString(),
      items: (json['items'] as List<dynamic>? ?? [])
          .map((e) => PurchaseOrderItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
    );
  }
}
