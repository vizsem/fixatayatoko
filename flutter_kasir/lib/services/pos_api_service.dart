import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/pos_models.dart';

class PosApiException implements Exception {
  final String message;
  final int? statusCode;
  PosApiException(this.message, [this.statusCode]);

  @override
  String toString() => message;
}

class PosApiService {
  final String baseUrl;
  final String token;

  PosApiService({required this.baseUrl, required this.token});

  String get _cleanBase => baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (token.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  static Future<Map<String, dynamic>> login({
    required String baseUrl,
    required String email,
    required String password,
  }) async {
    final cleanBase = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final resp = await http
        .post(
          Uri.parse('$cleanBase/api/pos/auth'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'email': email, 'password': password}),
        )
        .timeout(const Duration(seconds: 15));

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode >= 400 || data['ok'] != true) {
      throw PosApiException(data['error']?.toString() ?? 'Login gagal', resp.statusCode);
    }
    return data;
  }

  Future<({List<PosProduct> products, List<PosCategory> categories, List<PosWarehouse> warehouses, String syncedAt})>
      fetchCatalog() async {
    final resp = await http
        .get(Uri.parse('$_cleanBase/api/pos/products'), headers: _headers)
        .timeout(const Duration(seconds: 25));

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode >= 400 || data['ok'] != true) {
      throw PosApiException(data['error']?.toString() ?? 'Gagal sinkron produk', resp.statusCode);
    }

    final products = (data['products'] as List<dynamic>? ?? [])
        .map((e) => PosProduct.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    final categories = (data['categories'] as List<dynamic>? ?? [])
        .map((e) => PosCategory.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    final warehouses = (data['warehouses'] as List<dynamic>? ?? [])
        .map((e) => PosWarehouse.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();

    return (
      products: products,
      categories: categories,
      warehouses: warehouses,
      syncedAt: (data['syncedAt'] ?? DateTime.now().toIso8601String()).toString(),
    );
  }

  Future<bool> submitOrder(Map<String, dynamic> payload) async {
    final resp = await http
        .post(
          Uri.parse('$_cleanBase/api/pos/orders'),
          headers: _headers,
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 15));

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode >= 400 || data['ok'] != true) {
      throw PosApiException(data['error']?.toString() ?? 'Gagal kirim order', resp.statusCode);
    }
    return true;
  }

  Future<List<Map<String, dynamic>>> fetchRecentOrders() async {
    final resp = await http
        .get(Uri.parse('$_cleanBase/api/pos/orders'), headers: _headers)
        .timeout(const Duration(seconds: 15));

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode >= 400 || data['ok'] != true) {
      throw PosApiException(data['error']?.toString() ?? 'Gagal muat riwayat order', resp.statusCode);
    }
    return (data['orders'] as List<dynamic>? ?? [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  Future<Map<String, dynamic>> generateQris({
    required String referenceNo,
    required double amount,
    String description = 'Pembelian Kasir AtayaToko',
  }) async {
    final resp = await http
        .post(
          Uri.parse('$_cleanBase/api/pos/qris'),
          headers: _headers,
          body: jsonEncode({
            'referenceNo': referenceNo,
            'amount': amount,
            'description': description,
          }),
        )
        .timeout(const Duration(seconds: 15));

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode >= 400 || data['ok'] != true) {
      throw PosApiException(data['error']?.toString() ?? 'Gagal generate QRIS', resp.statusCode);
    }
    return data;
  }

  Future<bool> checkQrisPaid(String referenceNo) async {
    final resp = await http
        .get(
          Uri.parse('$_cleanBase/api/pos/qris?referenceNo=${Uri.encodeComponent(referenceNo)}'),
          headers: _headers,
        )
        .timeout(const Duration(seconds: 12));

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode >= 400 || data['ok'] != true) {
      return false;
    }
    return data['paid'] == true;
  }
}

