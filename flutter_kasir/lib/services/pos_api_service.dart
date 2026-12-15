import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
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
  String token;
  Future<bool>? _refreshInFlight;

  PosApiService({required this.baseUrl, required this.token});

  String get _cleanBase => baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (token.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  Future<bool> _refreshAccessToken() async {
    if (_refreshInFlight != null) return _refreshInFlight!;
    final future = () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final refreshToken = prefs.getString('refresh_token') ?? '';
        if (refreshToken.isEmpty) return false;
        final resp = await http
            .put(
              Uri.parse('$_cleanBase/api/pos/auth'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({'refreshToken': refreshToken}),
            )
            .timeout(const Duration(seconds: 15));
        if (resp.statusCode != 200) return false;
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        final newToken = (data['token'] ?? '').toString();
        final newRefresh = (data['refreshToken'] ?? refreshToken).toString();
        if (data['ok'] != true || newToken.isEmpty) return false;
        token = newToken;
        await prefs.setString('auth_token', newToken);
        if (newRefresh.isNotEmpty) {
          await prefs.setString('refresh_token', newRefresh);
        }
        return true;
      } catch (_) {
        return false;
      } finally {
        _refreshInFlight = null;
      }
    }();
    _refreshInFlight = future;
    return future;
  }

  Future<http.Response> _authedRequest(Future<http.Response> Function() fn) async {
    var resp = await fn();
    if (resp.statusCode == 401) {
      final refreshed = await _refreshAccessToken();
      if (refreshed) {
        resp = await fn();
      }
    }
    return resp;
  }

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
    final resp = await _authedRequest(
      () => http.get(Uri.parse('$_cleanBase/api/pos/products'), headers: _headers).timeout(const Duration(seconds: 25)),
    );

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
    final resp = await _authedRequest(
      () => http
          .post(
            Uri.parse('$_cleanBase/api/pos/orders'),
            headers: _headers,
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 15)),
    );

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode >= 400 || data['ok'] != true) {
      throw PosApiException(data['error']?.toString() ?? 'Gagal kirim order', resp.statusCode);
    }
    return true;
  }

  Future<List<Map<String, dynamic>>> fetchRecentOrders() async {
    final resp = await _authedRequest(
      () => http.get(Uri.parse('$_cleanBase/api/pos/orders'), headers: _headers).timeout(const Duration(seconds: 15)),
    );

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
    final resp = await _authedRequest(
      () => http
          .post(
            Uri.parse('$_cleanBase/api/pos/qris'),
            headers: _headers,
            body: jsonEncode({
              'referenceNo': referenceNo,
              'amount': amount,
              'description': description,
            }),
          )
          .timeout(const Duration(seconds: 15)),
    );

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode >= 400 || data['ok'] != true) {
      throw PosApiException(data['error']?.toString() ?? 'Gagal generate QRIS', resp.statusCode);
    }
    return data;
  }

  Future<bool> checkQrisPaid(String referenceNo) async {
    final resp = await _authedRequest(
      () => http
          .get(
            Uri.parse('$_cleanBase/api/pos/qris?referenceNo=${Uri.encodeComponent(referenceNo)}'),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 12)),
    );

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode >= 400 || data['ok'] != true) {
      return false;
    }
    return data['paid'] == true;
  }

  Future<List<PosSupplier>> fetchSuppliers() async {
    final resp = await _authedRequest(
      () => http.get(Uri.parse('$_cleanBase/api/pos/suppliers'), headers: _headers).timeout(const Duration(seconds: 15)),
    );

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode >= 400 || data['ok'] != true) {
      throw PosApiException(data['error']?.toString() ?? 'Gagal memuat supplier', resp.statusCode);
    }
    return (data['suppliers'] as List<dynamic>? ?? [])
        .map((e) => PosSupplier.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<List<PurchaseOrderSummary>> fetchPurchases({String? status}) async {
    final query = (status != null && status.isNotEmpty && status != 'ALL')
        ? '?status=${Uri.encodeComponent(status)}'
        : '';
    final resp = await _authedRequest(
      () => http.get(Uri.parse('$_cleanBase/api/pos/purchases$query'), headers: _headers).timeout(const Duration(seconds: 15)),
    );

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode >= 400 || data['ok'] != true) {
      throw PosApiException(data['error']?.toString() ?? 'Gagal memuat daftar PO', resp.statusCode);
    }
    return (data['purchases'] as List<dynamic>? ?? [])
        .map((e) => PurchaseOrderSummary.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<Map<String, dynamic>> createPurchaseOrder({
    required String supplierId,
    required String warehouseId,
    required String paymentStatus,
    required List<Map<String, dynamic>> items,
    String? notes,
    bool autoReceive = false,
  }) async {
    final resp = await _authedRequest(
      () => http
          .post(
            Uri.parse('$_cleanBase/api/pos/purchases'),
            headers: _headers,
            body: jsonEncode({
              'supplierId': supplierId,
              'warehouseId': warehouseId,
              'paymentStatus': paymentStatus,
              'notes': notes,
              'autoReceive': autoReceive,
              'items': items,
            }),
          )
          .timeout(const Duration(seconds: 20)),
    );

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode >= 400 || data['ok'] != true) {
      throw PosApiException(data['error']?.toString() ?? 'Gagal membuat PO', resp.statusCode);
    }
    return data;
  }

  Future<Map<String, dynamic>> receivePurchaseOrder({
    required String poId,
    required String warehouseId,
    String? expiryDate,
    List<Map<String, dynamic>>? receivedItems,
  }) async {
    final resp = await _authedRequest(
      () => http
          .post(
            Uri.parse('$_cleanBase/api/pos/purchases/${Uri.encodeComponent(poId)}/receive'),
            headers: _headers,
            body: jsonEncode({
              'warehouseId': warehouseId,
              if (expiryDate != null && expiryDate.isNotEmpty) 'expiryDate': expiryDate,
              if (receivedItems != null) 'receivedItems': receivedItems,
            }),
          )
          .timeout(const Duration(seconds: 20)),
    );

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode >= 400 || data['ok'] != true) {
      throw PosApiException(data['error']?.toString() ?? 'Gagal menerima barang PO', resp.statusCode);
    }
    return data;
  }

  Future<String> uploadPoProof({
    required String poId,
    required String fileName,
    required String imageBase64,
  }) async {
    final resp = await _authedRequest(
      () => http
          .post(
            Uri.parse('$_cleanBase/api/pos/purchases/upload-proof'),
            headers: _headers,
            body: jsonEncode({
              'poId': poId,
              'fileName': fileName,
              'imageBase64': imageBase64,
            }),
          )
          .timeout(const Duration(seconds: 25)),
    );

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode >= 400 || data['ok'] != true) {
      throw PosApiException(data['error']?.toString() ?? 'Gagal unggah foto nota', resp.statusCode);
    }
    return (data['proofUrl'] ?? '').toString();
  }
}
