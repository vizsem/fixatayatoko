import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/rak_models.dart';

class RakApiService {
  RakApiService({required this.baseUrl, required this.token});

  String baseUrl;
  String token;

  String get _cleanBase => baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      };

  static Future<({String token, String email, String role})> login({
    required String baseUrl,
    required String email,
    required String password,
  }) async {
    final cleanBase = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final res = await http.post(
      Uri.parse('$cleanBase/api/pos/auth'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email.trim(), 'password': password}),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200 || body['ok'] != true) {
      throw Exception(body['error'] ?? 'Login gagal (${res.statusCode})');
    }
    final user = (body['user'] as Map<String, dynamic>?) ?? {};
    return (
      token: (body['token'] ?? '').toString(),
      email: (user['email'] ?? email).toString(),
      role: (user['role'] ?? 'staff').toString().toLowerCase(),
    );
  }

  Future<({List<RakProduct> products, List<RakWarehouse> warehouses, List<String> categories})> fetchCatalog() async {
    final res = await http.get(
      Uri.parse('$_cleanBase/api/pos/products'),
      headers: _headers,
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'Gagal mengambil katalog (${res.statusCode})');
    }
    final prods = (body['products'] as List<dynamic>? ?? [])
        .map((e) => RakProduct.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    final whs = (body['warehouses'] as List<dynamic>? ?? [])
        .map((e) => RakWarehouse.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    final cats = (body['categories'] as List<dynamic>? ?? [])
        .map((e) => (Map<String, dynamic>.from(e as Map)['name'] ?? '').toString().trim())
        .where((name) => name.isNotEmpty)
        .toList();
    return (products: prods, warehouses: whs, categories: cats);
  }

  Future<RakProduct> createProduct({
    required String name,
    required String unit,
    required String category,
    String barcode = '',
    String sku = '',
    double price = 0,
    double costPrice = 0,
    double initialStock = 0,
    String location = '',
    String warehouseId = 'gudang-utama',
  }) async {
    final res = await http.post(
      Uri.parse('$_cleanBase/api/pos/products'),
      headers: _headers,
      body: jsonEncode({
        'name': name.trim(),
        'unit': unit.trim().toUpperCase(),
        'category': category.trim(),
        'barcode': barcode.trim(),
        'sku': sku.trim(),
        'price': price,
        'costPrice': costPrice,
        'initialStock': initialStock,
        'location': location.trim(),
        'warehouseId': warehouseId,
      }),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200 || body['ok'] != true) {
      throw Exception(body['error'] ?? 'Gagal menambah produk (${res.statusCode})');
    }
    return RakProduct.fromJson(Map<String, dynamic>.from(body['product'] as Map));
  }

  Future<RakProduct?> lookupByBarcode(String barcode) async {
    final clean = barcode.trim();
    if (clean.isEmpty) return null;
    final res = await http
        .get(
          Uri.parse('$_cleanBase/api/pos/products?barcode=${Uri.encodeComponent(clean)}'),
          headers: _headers,
        )
        .timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) return null;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    final list = body['products'] as List<dynamic>? ?? [];
    if (list.isEmpty) return null;
    return RakProduct.fromJson(Map<String, dynamic>.from(list.first as Map));
  }

  Future<void> updateBarcode({
    required String productId,
    required String barcode,
    required String target, // 'main' | 'unit'
    String? unitCode,
    bool allowClear = false,
  }) async {
    final res = await http.patch(
      Uri.parse('$_cleanBase/api/pos/products/$productId/barcode'),
      headers: _headers,
      body: jsonEncode({
        'barcode': barcode.trim(),
        'target': target,
        if (unitCode != null) 'unitCode': unitCode,
        'allowClear': allowClear,
      }),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200 || body['ok'] != true) {
      throw Exception(body['error'] ?? 'Gagal menyimpan barcode (${res.statusCode})');
    }
  }

  Future<void> updateProductDetails({
    required String productId,
    String? location,
    String? expiredDate,
    double? costPrice,
    double? price,
    double? wholesalePrice,
    int? minWholesale,
    List<RakUnit>? units,
  }) async {
    final payload = <String, dynamic>{};
    if (location != null) payload['location'] = location;
    if (expiredDate != null) payload['expiredDate'] = expiredDate;
    if (costPrice != null) payload['costPrice'] = costPrice;
    if (price != null) payload['price'] = price;
    if (wholesalePrice != null) payload['wholesalePrice'] = wholesalePrice;
    if (minWholesale != null) payload['minWholesale'] = minWholesale;
    if (units != null) payload['units'] = units.map((u) => u.toJson()).toList();

    final res = await http.patch(
      Uri.parse('$_cleanBase/api/pos/products/$productId/pricing'),
      headers: _headers,
      body: jsonEncode(payload),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200 || body['ok'] != true) {
      throw Exception(body['error'] ?? 'Gagal memperbarui produk (${res.statusCode})');
    }
  }

  Future<Map<String, DailyCheckStatus>> fetchDailyChecks(String warehouseId) async {
    final res = await http.get(
      Uri.parse('$_cleanBase/api/pos/inventory/daily-check?warehouseId=${Uri.encodeComponent(warehouseId)}'),
      headers: _headers,
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'Gagal memuat status daily check');
    }
    final raw = (body['checkedByProductId'] as Map<String, dynamic>? ?? {});
    return raw.map(
      (k, v) => MapEntry(k, DailyCheckStatus.fromJson(Map<String, dynamic>.from(v as Map))),
    );
  }

  Future<({double diff, double totalStock, DailyCheckStatus status})> submitDailyCheck({
    required String productId,
    required String warehouseId,
    required double physicalStock,
    String? notes,
  }) async {
    final res = await http.post(
      Uri.parse('$_cleanBase/api/pos/inventory/daily-check'),
      headers: _headers,
      body: jsonEncode({
        'productId': productId,
        'warehouseId': warehouseId,
        'physicalStock': physicalStock,
        if (notes != null && notes.isNotEmpty) 'notes': notes,
      }),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200 || body['ok'] != true) {
      throw Exception(body['error'] ?? 'Gagal menyimpan daily check');
    }
    return (
      diff: ((body['diff'] ?? 0) as num).toDouble(),
      totalStock: ((body['totalStock'] ?? 0) as num).toDouble(),
      status: DailyCheckStatus(
        physicalStock: physicalStock,
        diff: ((body['diff'] ?? 0) as num).toDouble(),
        checkedAt: (body['checkedAt'] ?? '').toString(),
        checkedBy: (body['checkedBy'] ?? '').toString(),
      ),
    );
  }
}

