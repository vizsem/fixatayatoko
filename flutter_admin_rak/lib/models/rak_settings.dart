import 'package:shared_preferences/shared_preferences.dart';

class RakSettings {
  final bool hapticEnabled;
  final bool autoTorch;
  final String scanAction; // 'view' | 'edit' | 'daily_check'
  final String defaultWarehouseId;
  final bool priceEditLocked;
  final List<double> marginPresets;
  final String printerMac;
  final String printerName;
  final int paperWidthMm;

  const RakSettings({
    this.hapticEnabled = true,
    this.autoTorch = false,
    this.scanAction = 'edit',
    this.defaultWarehouseId = 'gudang-utama',
    this.priceEditLocked = false,
    this.marginPresets = const [10, 15, 20],
    this.printerMac = '',
    this.printerName = '',
    this.paperWidthMm = 58,
  });

  RakSettings copyWith({
    bool? hapticEnabled,
    bool? autoTorch,
    String? scanAction,
    String? defaultWarehouseId,
    bool? priceEditLocked,
    List<double>? marginPresets,
    String? printerMac,
    String? printerName,
    int? paperWidthMm,
  }) {
    return RakSettings(
      hapticEnabled: hapticEnabled ?? this.hapticEnabled,
      autoTorch: autoTorch ?? this.autoTorch,
      scanAction: scanAction ?? this.scanAction,
      defaultWarehouseId: defaultWarehouseId ?? this.defaultWarehouseId,
      priceEditLocked: priceEditLocked ?? this.priceEditLocked,
      marginPresets: marginPresets ?? this.marginPresets,
      printerMac: printerMac ?? this.printerMac,
      printerName: printerName ?? this.printerName,
      paperWidthMm: paperWidthMm ?? this.paperWidthMm,
    );
  }

  static Future<RakSettings> load() async {
    final p = await SharedPreferences.getInstance();
    final rawPresets = p.getString('rak_margin_presets') ?? '10,15,20';
    final parsedPresets = rawPresets
        .split(',')
        .map((e) => double.tryParse(e.trim()))
        .whereType<double>()
        .where((v) => v > 0)
        .toList();
    return RakSettings(
      hapticEnabled: p.getBool('rak_haptic') ?? true,
      autoTorch: p.getBool('rak_auto_torch') ?? false,
      scanAction: p.getString('rak_scan_action') ?? 'edit',
      defaultWarehouseId: p.getString('rak_default_wh') ?? 'gudang-utama',
      priceEditLocked: p.getBool('rak_price_locked') ?? false,
      marginPresets: parsedPresets.length == 3 ? parsedPresets : const [10, 15, 20],
      printerMac: p.getString('rak_printer_mac') ?? '',
      printerName: p.getString('rak_printer_name') ?? '',
      paperWidthMm: p.getInt('rak_paper_mm') ?? 58,
    );
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setBool('rak_haptic', hapticEnabled);
    await p.setBool('rak_auto_torch', autoTorch);
    await p.setString('rak_scan_action', scanAction);
    await p.setString('rak_default_wh', defaultWarehouseId);
    await p.setBool('rak_price_locked', priceEditLocked);
    await p.setString('rak_margin_presets', marginPresets.map((e) => e.toStringAsFixed(0)).join(','));
    await p.setString('rak_printer_mac', printerMac);
    await p.setString('rak_printer_name', printerName);
    await p.setInt('rak_paper_mm', paperWidthMm);
  }
}

class DailyProgress {
  final int barcodeCount;
  final int locationCount;
  final int priceCount;
  final int dailyCheckCount;

  const DailyProgress({
    this.barcodeCount = 0,
    this.locationCount = 0,
    this.priceCount = 0,
    this.dailyCheckCount = 0,
  });

  static String get _todayKey => DateTime.now().toIso8601String().substring(0, 10);

  static Future<DailyProgress> load() async {
    final p = await SharedPreferences.getInstance();
    final d = _todayKey;
    return DailyProgress(
      barcodeCount: p.getInt('rak_prog_${d}_barcode') ?? 0,
      locationCount: p.getInt('rak_prog_${d}_location') ?? 0,
      priceCount: p.getInt('rak_prog_${d}_price') ?? 0,
      dailyCheckCount: p.getInt('rak_prog_${d}_check') ?? 0,
    );
  }

  static Future<DailyProgress> increment(String field) async {
    final p = await SharedPreferences.getInstance();
    final key = 'rak_prog_${_todayKey}_$field';
    final next = (p.getInt(key) ?? 0) + 1;
    await p.setInt(key, next);
    return load();
  }
}
