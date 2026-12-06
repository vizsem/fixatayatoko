import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

class BarcodeScannerDialog extends StatefulWidget {
  const BarcodeScannerDialog({
    super.key,
    this.title = 'Scan Barcode Produk',
    this.autoTorch = false,
    this.hapticEnabled = true,
  });

  final String title;
  final bool autoTorch;
  final bool hapticEnabled;

  static Future<String?> scan(
    BuildContext context, {
    String title = 'Scan Barcode Produk',
    bool autoTorch = false,
    bool hapticEnabled = true,
  }) async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Kamera scanner hanya tersedia di Android/iOS.')),
      );
      return null;
    }
    return Navigator.of(context).push<String>(
      PageRouteBuilder(
        opaque: false,
        barrierDismissible: true,
        barrierColor: Colors.black54,
        pageBuilder: (_, __, ___) => BarcodeScannerDialog(
          title: title,
          autoTorch: autoTorch,
          hapticEnabled: hapticEnabled,
        ),
      ),
    );
  }

  @override
  State<BarcodeScannerDialog> createState() => _BarcodeScannerDialogState();
}

class _BarcodeScannerDialogState extends State<BarcodeScannerDialog> {
  MobileScannerController? _ctrl;
  final _manualCtrl = TextEditingController();
  bool _handled = false;
  bool _checkingPermission = true;
  bool _hasPermission = false;
  bool _permanentlyDenied = false;

  @override
  void initState() {
    super.initState();
    _initCameraPermission();
  }

  Future<void> _initCameraPermission() async {
    setState(() => _checkingPermission = true);
    try {
      var status = await Permission.camera.status;
      if (!status.isGranted) {
        status = await Permission.camera.request();
      }
      if (!mounted) return;
      if (status.isGranted) {
        await _ctrl?.dispose();
        _ctrl = MobileScannerController(
          detectionSpeed: DetectionSpeed.noDuplicates,
          facing: CameraFacing.back,
          torchEnabled: widget.autoTorch,
          formats: const [BarcodeFormat.all],
        );
        setState(() {
          _hasPermission = true;
          _checkingPermission = false;
        });
      } else {
        setState(() {
          _hasPermission = false;
          _permanentlyDenied = status.isPermanentlyDenied;
          _checkingPermission = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _hasPermission = false;
          _checkingPermission = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _manualCtrl.dispose();
    _ctrl?.dispose();
    super.dispose();
  }

  void _submitManual() {
    final code = _manualCtrl.text.trim();
    if (code.isNotEmpty && !_handled) {
      _handled = true;
      if (widget.hapticEnabled) HapticFeedback.mediumImpact();
      Navigator.of(context).pop(code);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Center(
        child: Container(
          width: 340,
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
            boxShadow: const [
              BoxShadow(color: Colors.black38, blurRadius: 24, offset: Offset(0, 10)),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                color: const Color(0xFF0F172A),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    const Icon(Icons.qr_code_scanner, color: Color(0xFF34D399), size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        widget.title,
                        style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (_hasPermission && _ctrl != null) ...[
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        color: Colors.white,
                        icon: const Icon(Icons.flash_on, size: 20),
                        onPressed: () => _ctrl!.toggleTorch(),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        color: Colors.white,
                        icon: const Icon(Icons.cameraswitch, size: 20),
                        onPressed: () => _ctrl!.switchCamera(),
                      ),
                    ],
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      color: Colors.white,
                      icon: const Icon(Icons.close, size: 20),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 250,
                width: double.infinity,
                child: Container(
                  color: Colors.black,
                  child: _checkingPermission
                      ? const Center(child: CircularProgressIndicator(color: Colors.white))
                      : !_hasPermission
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(18),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.no_photography_outlined, size: 42, color: Colors.white70),
                                    const SizedBox(height: 8),
                                    const Text(
                                      'Izin Kamera Diperlukan',
                                      style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w800),
                                    ),
                                    const SizedBox(height: 12),
                                    FilledButton.icon(
                                      onPressed: () {
                                        if (_permanentlyDenied) {
                                          openAppSettings();
                                        } else {
                                          _initCameraPermission();
                                        }
                                      },
                                      icon: const Icon(Icons.settings, size: 16),
                                      label: Text(_permanentlyDenied ? 'Buka Pengaturan HP' : 'Izinkan Kamera'),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          : Stack(
                              children: [
                                MobileScanner(
                                  controller: _ctrl!,
                                  errorBuilder: (context, error, child) => Center(
                                    child: Padding(
                                      padding: const EdgeInsets.all(16),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.error_outline, color: Colors.amberAccent, size: 32),
                                          const SizedBox(height: 6),
                                          Text(
                                            'Kamera bermasalah: ${error.errorDetails?.message ?? error.errorCode.name}',
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                                          ),
                                          const SizedBox(height: 10),
                                          OutlinedButton(
                                            onPressed: _initCameraPermission,
                                            child: const Text('Coba Lagi', style: TextStyle(color: Colors.white)),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  onDetect: (capture) {
                                    if (_handled) return;
                                    for (final barcode in capture.barcodes) {
                                      final code = barcode.rawValue?.trim();
                                      if (code != null && code.isNotEmpty) {
                                        _handled = true;
                                        if (widget.hapticEnabled) HapticFeedback.mediumImpact();
                                        Navigator.of(context).pop(code);
                                        break;
                                      }
                                    }
                                  },
                                ),
                                Center(
                                  child: Container(
                                    width: 220,
                                    height: 110,
                                    decoration: BoxDecoration(
                                      border: Border.all(color: const Color(0xFF34D399), width: 2.5),
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _manualCtrl,
                        onSubmitted: (_) => _submitManual(),
                        decoration: InputDecoration(
                          hintText: 'Atau ketik kode barcode...',
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: _submitManual,
                      child: const Text('Pakai'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
